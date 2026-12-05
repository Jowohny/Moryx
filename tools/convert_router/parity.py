"""Check the converted MLX router answers like the original openjev PyTorch model.

Packs each request with openjev's own Packer, runs it through both models with the same
block-diagonal mask, and compares P(yes) per tool question. Exit 1 if max |Δ| > TOLERANCE.

The PyTorch reference builds the block mask itself instead of calling `dm.answer`: with current
transformers, openjev's `create_causal_mask(..., and_mask_function=...)` returns None and its
forward silently runs a plain causal mask (question blocks see each other), which is not how the
model was meant to be scored.
"""
import json
import os
import sys
from pathlib import Path

import mlx.core as mx
import mlx.nn as nn
import numpy as np
import torch
from mlx_lm import load
from openjev.infer import DecisionModel
from openjev.schema import Noul

ADAPTER = "s1lv3rj1nx/openjev-general-lora"
ROUTER = Path(os.environ.get("ROUTER_OUT", Path(__file__).resolve().parents[2] / "Models" / "Router"))
# Measured: bf16 0.058, 8-bit 0.084, 4-bit 0.196 (bf16 rounding alone exceeds 0.05).
TOLERANCE = 0.10

# ponytail: starter tool list; sub-project 2 reruns this with the real tools.
TOOLS = {
    "calendar": "Does answering this request need the user's calendar?",
    "weather": "Does answering this request need the weather forecast?",
    "email": "Does this request involve reading or writing an email?",
    "list": "Does this request involve a list, like groceries or to-dos?",
    "messages": "Does this request involve sending or reading text messages?",
    "web_search": "Does answering this request need a web search?",
    "no_tool": "Can this request be answered without any tool?",
}
REQUESTS = [
    "What's on my calendar this afternoon?",
    "Should I bring a jacket tonight?",
    "Text Sam that I'm running fifteen minutes late.",
    "Add oat milk and spinach to my grocery list.",
    "Draft an email to my landlord about the broken heater.",
    "Who won the game last night?",
    "What's 18 percent of 64?",
    "Am I free for dinner Friday, and will it rain?",
    "Read me my latest email from Priya.",
    "Tell me a joke.",
]


def load_scorer():
    path = ROUTER / "scorer.safetensors"
    if not path.exists():
        return None
    w = mx.load(str(path))
    eps = json.loads((ROUTER / "router_format.json").read_text())["scorer_layer_norm_eps"]

    def scorer(h):
        h = mx.fast.layer_norm(h.astype(mx.float32), w["scorer.0.weight"].astype(mx.float32),
                               w["scorer.0.bias"].astype(mx.float32), eps)
        h = h @ w["scorer.1.weight"].astype(mx.float32).T + w["scorer.1.bias"].astype(mx.float32)
        h = nn.gelu(h)  # erf GELU, same as torch.nn.GELU()
        return (h @ w["scorer.3.weight"].astype(mx.float32).T + w["scorer.3.bias"].astype(mx.float32))[:, 0]

    return scorer


def mlx_p_yes(model, scorer, packed, yes_id: int, no_id: int) -> np.ndarray:
    ids = mx.array(packed.input_ids.numpy())[None]
    mask = mx.array(block_mask(packed))[None, None]

    inner = model.model
    h = inner.embed_tokens(ids)
    for layer in inner.layers:
        h = layer(h, mask, None)
    h = inner.norm(h)
    markers = h[0, mx.array(packed.marker_pos.numpy())]
    vocab = model.lm_head(markers) if hasattr(model, "lm_head") else inner.embed_tokens.as_linear(markers)
    logits = (vocab[:, yes_id] - vocab[:, no_id]).astype(mx.float32)
    if scorer is not None:
        logits = logits + scorer(markers)
    logits = np.array(logits)
    return grouped_softmax(logits, packed.marker_block.numpy())


def block_mask(packed) -> np.ndarray:
    b = packed.block_id.numpy()
    L = len(b)
    return np.tril(np.ones((L, L), dtype=bool)) & ((b[None, :] == 0) | (b[:, None] == b[None, :]))


def torch_p_yes(dm, packed) -> np.ndarray:
    dec = dm.model
    with torch.no_grad():
        mask = torch.from_numpy(block_mask(packed))[None, None]
        h = dec._base.model(input_ids=packed.input_ids[None], attention_mask=mask).last_hidden_state[0]
        m = h[packed.marker_pos]
        v = dec._base.lm_head(m)
        logits = (v[:, dec.yes_id] - v[:, dec.no_id]).float()
        if dec.scorer is not None:
            logits = logits + dec.scorer(m.float()).squeeze(-1)
    return grouped_softmax(logits.numpy(), packed.marker_block.numpy())


def grouped_softmax(logits: np.ndarray, groups: np.ndarray) -> np.ndarray:
    out = np.empty_like(logits)
    for g in np.unique(groups):
        sel = groups == g
        e = np.exp(logits[sel] - logits[sel].max())
        out[sel] = e / e.sum()
    return out


def main() -> None:
    dm = DecisionModel.from_pretrained(ADAPTER, device="cpu")
    model, _ = load(str(ROUTER))
    scorer = load_scorer()
    questions = {k: Noul(instructions=v) for k, v in TOOLS.items()}
    yes_id, no_id = dm.model.yes_id, dm.model.no_id

    worst = 0.0
    print(f"{'request':<48} {'tool':<11} {'torch':>6} {'mlx':>6} {'Δ':>6}")
    for req in REQUESTS:
        packed = dm.packer.pack(req, questions)
        ref = torch_p_yes(dm, packed)
        probs = mlx_p_yes(model, scorer, packed, yes_id, no_id)
        blocks = packed.marker_block.numpy()
        for qi, qid in enumerate(packed.question_ids, start=1):
            p_mlx = float(probs[blocks == qi][1])  # Noul options are ["no", "yes"]
            p_ref = float(ref[blocks == qi][1])
            d = abs(p_mlx - p_ref)
            worst = max(worst, d)
            print(f"{req[:47]:<48} {qid:<11} {p_ref:6.3f} {p_mlx:6.3f} {d:6.3f}")
    print(f"\nmax |Δ| = {worst:.4f} (tolerance {TOLERANCE})")
    sys.exit(0 if worst <= TOLERANCE else 1)


if __name__ == "__main__":
    main()
