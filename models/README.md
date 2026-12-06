# Detailed tagger models (v3.1.4)

The app bundles two Core ML packages. They're over GitHub's 100 MB file limit, so they live as assets of the GitHub
release **models-v1** (`JoyTag.mlpackage.zip`, `WDTagger.mlpackage.zip`, `models.sha256`). `build.sh` copies them from
`$SV_MODELS` (default `../models-src`) and, if they're missing, downloads + verifies them from that release with `gh`:

```
gh release download models-v1 -R Hellsbutt/sticker-vault-ios -D ../models-src   # manual equivalent, then unzip
```

| Package | Source | Labels | Weights | Size |
|---|---|---|---|---|
| JoyTag.mlpackage | fancyfeast/joytag (fpgaminer JoyTag ViT-B/16, 448 px, CLIP norm) | 5813 (`Resources/tagger/JoyTag-tags.txt`) | fp16 (int8 drifted up to 0.22) | ~176 MB |
| WDTagger.mlpackage | SmilingWolf/wd-vit-tagger-v3 (timm ViT-B/16, 448 px, BGR, mean/std 0.5) | 10861 incl. 4 ratings (`Resources/tagger/WDTagger-tags.csv`) | int8 per-channel | ~91 MB |

Both take a 448×448 RGB image (`image`, 0–255) and output sigmoid probabilities (`probs`); normalisation (and WD's
RGB→BGR) is baked in. Regenerate:

```
python3 -m venv mlvenv && . mlvenv/bin/activate
pip install torch torchvision --index-url https://download.pytorch.org/whl/cpu && pip install coremltools timm safetensors pillow einops
# joytag/: config.json, model.safetensors, top_tags.txt from huggingface.co/fancyfeast/joytag + Models.py from github.com/fpgaminer/joytag
# wd/: config.json, model.safetensors, selected_tags.csv from huggingface.co/SmilingWolf/wd-vit-tagger-v3
PYTHONPATH=stubs:joytag python convert.py joytag && python convert.py wd
PYTHONPATH=stubs:joytag python sanity.py wd some.png    # PyTorch top tags + int8 drift check
```

The app compiles the packages on first use (`MLModel.compileModel`) and caches them in Application Support/Models.
