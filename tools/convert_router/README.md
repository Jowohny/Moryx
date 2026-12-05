# Router conversion

Builds Moryx's bundled router: `s1lv3rj1nx/openjev-general-lora` merged into `Qwen/Qwen3-1.7B`,
converted to 8-bit MLX (`ROUTER_BITS=4|8|16` to change), written to `Models/Router/` (git-ignored, ~1.7 GB).

```sh
cd tools/convert_router
uv run python convert.py   # downloads ~4 GB once, writes Models/Router/
uv run python parity.py    # converted MLX vs original PyTorch: P(yes) per tool question
```

`parity.py` packs 10 sample requests × 7 starter tool questions with openjev's own packer, runs
both models with the same block mask, and fails if any probability differs by more than 0.10
(measured max: bf16 0.058, 8-bit 0.084, 4-bit 0.196 — the router's probabilities are sensitive to rounding, hence 8-bit). The checkpoint also has a small learned scoring head; it is exported to `scorer.safetensors` and added to the yes−no logit.

`Models/Router/router_format.json` records the packing settings (preamble, option template,
marker, yes/no token ids) the Swift router must reproduce.
