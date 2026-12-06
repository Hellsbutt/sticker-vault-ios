import sys, torch, csv, numpy as np
from PIL import Image
from convert import build
torch.set_grad_enabled(False)
def prep(path):
    im = Image.open(path).convert("RGBA"); bg = Image.new("RGBA", im.size, (255,255,255,255)); bg.alpha_composite(im); im = bg.convert("RGB")
    s = max(im.size); sq = Image.new("RGB",(s,s),"white"); sq.paste(im,((s-im.width)//2,(s-im.height)//2))
    return torch.from_numpy(np.asarray(sq.resize((448,448), Image.BICUBIC)).copy()).permute(2,0,1).float().unsqueeze(0)/255
def quant(model):
    for mod in model.modules():
        if isinstance(mod,(torch.nn.Linear,torch.nn.Conv2d)):
            w=mod.weight.data; flat=w.reshape(w.shape[0],-1); sc=flat.abs().amax(1,keepdim=True).clamp(min=1e-12)/127
            mod.weight.data=(torch.round(flat/sc).clamp(-127,127)*sc).reshape(w.shape).half().float()
which=sys.argv[1]; img=prep(sys.argv[2])
w,_=build(which)
labels=[l.strip() for l in open("joytag/top_tags.txt") if l.strip()] if which=="joytag" else [r['name'] for r in csv.DictReader(open("wd/selected_tags.csv"))]
p=w(img)[0]; quant(w); q=w(img)[0]
print("labels",len(labels),"out",p.shape[0],"max abs diff after int8 sim",float((p-q).abs().max()))
for i in torch.argsort(p,descending=True)[:12]: print(f"{labels[i]:30s} {p[i]:.3f} {q[i]:.3f}")
