import sys, json, torch, torch.nn.functional as F, numpy as np, coremltools as ct
from safetensors.torch import load_file
import coremltools.optimize.coreml as cto
torch.set_grad_enabled(False)

class JoyWrap(torch.nn.Module):
    def __init__(s, m):
        super().__init__(); s.m = m
        s.register_buffer("mean", torch.tensor([0.48145466,0.4578275,0.40821073]).view(1,3,1,1))
        s.register_buffer("std", torch.tensor([0.26862954,0.26130258,0.27577711]).view(1,3,1,1))
    def forward(s, image):            # RGB 0..1
        return torch.sigmoid(s.m({'image': (image - s.mean) / s.std})['tags'])

class WDWrap(torch.nn.Module):
    def __init__(s, m): super().__init__(); s.m = m
    def forward(s, image):            # RGB 0..1 -> BGR, (x-0.5)/0.5
        x = image[:, [2,1,0]]
        return torch.sigmoid(s.m((x - 0.5) / 0.5))

def build(which):
    if which == "joytag":
        sys.path.insert(0, "joytag"); from Models import VisionModel
        import Models as JM
        m = VisionModel.load_model("joytag").eval()
        pe = JM.sinusoidal_position_embedding(448 // 16, 448 // 16, 768, torch.float32, "cpu").detach().clone()
        def vit_forward(self, batch):
            x = self.patch_embeddings(batch['image']).flatten(2).transpose(1, 2) + pe
            for b in self.blocks: x = b(x)
            x = self.norm(x).mean(dim=1)
            return {'tags': self.head(x)}
        # reference before patching
        xr = torch.rand(1,3,448,448); ref0 = m({'image': xr})['tags']
        type(m).forward = vit_forward
        def blk_forward(self, x):
            out = self.norm1(x)
            q, k, v = self.qkv_proj(out).split(768, dim=-1)
            q = q.reshape(1, 784, 12, 64).transpose(1, 2); k = k.reshape(1, 784, 12, 64).transpose(1, 2); v = v.reshape(1, 784, 12, 64).transpose(1, 2)
            out = F.scaled_dot_product_attention(q, k, v).transpose(1, 2).reshape(1, 784, 768)
            x = self.skip_init1(self.out_proj(out)) + x
            return self.skip_init2(self.mlp(self.norm2(x))) + x
        JM.ViTBlock.forward = blk_forward
        print("patched diff", float((m({'image': xr})['tags'] - ref0).abs().max()))
        w = JoyWrap(m).eval(); out = "JoyTag"
        labels = [l.strip() for l in open("joytag/top_tags.txt") if l.strip()]
    else:
        import timm
        m = timm.create_model("vit_base_patch16_224", img_size=448, class_token=False, global_pool="avg", fc_norm=False, act_layer="gelu_tanh", num_classes=10861, pretrained=False)
        m.load_state_dict(load_file("wd/model.safetensors")); m.eval(); w = WDWrap(m).eval(); out = "WDTagger"

    return w, out

if __name__ == '__main__':
    which = sys.argv[1]; w, out = build(which)
    x = torch.rand(1,3,448,448)
    ref = w(x)
    print(which, "torch out", ref.shape, float(ref.max()))
    tr = torch.jit.trace(w, x)
    ml = ct.convert(tr, inputs=[ct.ImageType(name="image", shape=(1,3,448,448), scale=1/255.0, color_layout=ct.colorlayout.RGB)],
                    outputs=[ct.TensorType(name="probs")], minimum_deployment_target=ct.target.iOS17,
                    compute_precision=ct.precision.FLOAT16, convert_to="mlprogram")
    cfg = cto.OptimizationConfig(global_config=cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel"))
    if which != 'joytag': ml = cto.linear_quantize_weights(ml, cfg)   # JoyTag drifts up to 0.22 with int8 -> keep fp16
    ml.short_description = f"{out} multi-label tagger (sigmoid probs), {'fp16' if which == 'joytag' else 'int8'} weights, 448x448 RGB"
    ml.save(f"{out}.mlpackage")
    print("saved", out)
