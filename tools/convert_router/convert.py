"""Merge openjev-general-lora into Qwen3-1.7B and convert it to 4-bit MLX for Moryx.

Output: <repo>/Models/Router/ (MLX weights, tokenizer, router_format.json).
"""
import json
import os
import shutil
import tempfile
from pathlib import Path

import torch
from safetensors.torch import save_file
from mlx_lm import convert
from openjev.infer import DecisionModel

ADAPTER = "s1lv3rj1nx/openjev-general-lora"
OUT = Path(os.environ.get("ROUTER_OUT", Path(__file__).resolve().parents[2] / "Models" / "Router"))
Q_BITS, Q_GROUP = int(os.environ.get("ROUTER_BITS", 8)), 64  # ROUTER_BITS=16 = no quantization


def main() -> None:
    dm = DecisionModel.from_pretrained(ADAPTER, device="cpu")  # merges the LoRA
    decoder = dm.model
    lm = decoder.lm.merge_and_unload() if hasattr(decoder.lm, "merge_and_unload") else decoder.lm
    packer = dm.packer

    with tempfile.TemporaryDirectory() as tmp:
        lm.to(torch.bfloat16).save_pretrained(tmp)
        packer.tok.save_pretrained(tmp)
        if OUT.exists():
            shutil.rmtree(OUT)
        OUT.parent.mkdir(parents=True, exist_ok=True)
        convert(hf_path=tmp, mlx_path=str(OUT), quantize=Q_BITS < 16, q_bits=min(Q_BITS, 8), q_group_size=Q_GROUP)

    fmt = {
        "source": ADAPTER,
        "preamble": packer.preamble,
        "option_template": packer.option_template,
        "marker": packer.marker,
        "marker_id": packer.marker_id,
        "marker_after": packer.marker_after,
        "cls_id": packer.cls_id,
        "sep_id": packer.sep_id,
        "max_state_len": packer.max_state_len,
        "yes_token_id": decoder.yes_id,
        "no_token_id": decoder.no_id,
        # score = (logit_yes - logit_no) + scorer(h), scorer = LayerNorm -> Linear -> GELU(erf) -> Linear
        "learned_head": decoder.scorer is not None,
        "scorer_layer_norm_eps": decoder.scorer[0].eps if decoder.scorer is not None else None,
        "q_bits": Q_BITS,
        "q_group_size": Q_GROUP,
    }
    if decoder.scorer is not None:
        # Small residual head on the marker hidden state (~4M params); MLX conversion doesn't carry it.
        head = {f"scorer.{k}": v.detach().to(torch.float16).contiguous() for k, v in decoder.scorer.state_dict().items()}
        save_file(head, str(OUT / "scorer.safetensors"))
    (OUT / "router_format.json").write_text(json.dumps(fmt, indent=2))
    size = sum(f.stat().st_size for f in OUT.iterdir()) / 1e9
    print(f"Wrote {OUT} ({size:.2f} GB)")
    print(json.dumps(fmt, indent=2))


if __name__ == "__main__":
    main()
