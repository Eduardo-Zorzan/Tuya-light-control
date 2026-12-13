#!/usr/bin/env python3
"""Train a personal Core ML mood head from exported catLight mood-examples.jsonl.

Usage:
    python3 train.py examples.jsonl --out MoodHead.mlpackage
    python3 train.py --fixture --out MoodHeadFixture.mlpackage
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import List, Tuple

import numpy as np

EMBEDDING_DIM = 200
EMBEDDING_ID = "msd-musicnn-v1"
SCHEMA_VERSION = "1"


def load_examples(path: Path) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    xs: List[List[float]] = []
    ys: List[List[float]] = []
    builtins: List[List[float]] = []
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            rec = json.loads(line)
            emb = rec["embedding"]
            if len(emb) != EMBEDDING_DIM:
                continue
            xs.append(emb)
            ys.append([rec["label"]["arousal"], rec["label"]["valence"]])
            builtins.append([rec["builtinMood"]["arousal"], rec["builtinMood"]["valence"]])
    if not xs:
        raise SystemExit(f"No valid {EMBEDDING_DIM}-dim examples found in {path}")
    return (
        np.asarray(xs, dtype=np.float32),
        np.asarray(ys, dtype=np.float32),
        np.asarray(builtins, dtype=np.float32),
    )


def build_torch_head(mean: np.ndarray, std: np.ndarray):
    import torch
    import torch.nn as nn

    class MoodHead(nn.Module):
        def __init__(self, m: np.ndarray, s: np.ndarray):
            super().__init__()
            self.register_buffer("mean", torch.tensor(m, dtype=torch.float32))
            self.register_buffer("std", torch.tensor(np.maximum(s, 1e-6), dtype=torch.float32))
            self.net = nn.Sequential(
                nn.Linear(EMBEDDING_DIM, 32),
                nn.ReLU(),
                nn.Dropout(0.2),
                nn.Linear(32, 2),
                nn.Tanh(),
            )

        def forward(self, embedding: torch.Tensor) -> torch.Tensor:
            x = (embedding - self.mean) / self.std
            return self.net(x)

    return MoodHead(mean, std)


def train_fold(
    x_tr: np.ndarray,
    y_tr: np.ndarray,
    x_val: np.ndarray | None = None,
    y_val: np.ndarray | None = None,
    epochs: int = 250,
    patience: int = 25,
    seed: int = 42,
):
    import torch
    import torch.nn as nn

    torch.manual_seed(seed)
    mean = x_tr.mean(axis=0)
    std = x_tr.std(axis=0) + 1e-6
    model = build_torch_head(mean, std)
    opt = torch.optim.AdamW(model.parameters(), lr=3e-3, weight_decay=1e-2)
    loss_fn = nn.L1Loss()

    xt = torch.tensor(x_tr, dtype=torch.float32)
    yt = torch.tensor(y_tr, dtype=torch.float32)
    xv = torch.tensor(x_val, dtype=torch.float32) if x_val is not None else None
    yv = torch.tensor(y_val, dtype=torch.float32) if y_val is not None else None

    best_loss = float("inf")
    best_state = None
    stale = 0

    for _ in range(epochs):
        model.train()
        opt.zero_grad()
        pred = model(xt)
        loss = loss_fn(pred, yt)
        loss.backward()
        opt.step()

        if xv is not None and yv is not None:
            model.eval()
            with torch.no_grad():
                vloss = loss_fn(model(xv), yv).item()
            if vloss < best_loss - 1e-4:
                best_loss = vloss
                best_state = {k: v.detach().clone() for k, v in model.state_dict().items()}
                stale = 0
            else:
                stale += 1
                if stale >= patience:
                    break

    if best_state is not None:
        model.load_state_dict(best_state)
    model.eval()
    return model


def export_coreml(model, out_path: Path) -> None:
    import coremltools as ct
    import torch

    model.eval()
    example = torch.zeros((1, EMBEDDING_DIM), dtype=torch.float32)
    traced = torch.jit.trace(model, example)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="embedding", shape=(1, EMBEDDING_DIM), dtype=np.float32)],
        outputs=[ct.TensorType(name="mood", dtype=np.float32)],
        minimum_deployment_target=ct.target.macOS14,
    )
    mlmodel.user_defined_metadata["catLight.mood.embeddingId"] = EMBEDDING_ID
    mlmodel.user_defined_metadata["catLight.mood.schemaVersion"] = SCHEMA_VERSION
    mlmodel.short_description = "catLight personal mood head (arousal, valence)"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    mlmodel.save(str(out_path))


def emit_fixture(out_path: Path) -> None:
    import torch

    torch.manual_seed(0)
    model = build_torch_head(np.zeros(EMBEDDING_DIM, dtype=np.float32), np.ones(EMBEDDING_DIM, dtype=np.float32))
    with torch.no_grad():
        for p in model.parameters():
            p.fill_(0.0)
        # Deterministic linear response on first two dimensions for unit tests
        model.net[0].weight[0, 0] = 1.0
        model.net[0].weight[1, 1] = 1.0
        model.net[3].weight[0, 0] = 0.5
        model.net[3].weight[1, 1] = -0.5
    export_coreml(model, out_path)
    print(f"Wrote deterministic fixture head to {out_path}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Train a personal catLight mood head.")
    parser.add_argument("examples", nargs="?", type=Path, help="Exported mood-examples.jsonl")
    parser.add_argument("--out", type=Path, default=Path("MoodHead.mlpackage"), help="Output .mlpackage path")
    parser.add_argument("--fixture", action="store_true", help="Emit tiny deterministic fixture head")
    args = parser.parse_args()

    if args.fixture:
        emit_fixture(args.out)
        return 0

    if args.examples is None:
        parser.error("Provide an examples.jsonl path or pass --fixture")

    x, y, builtins = load_examples(args.examples)
    builtin_mae = float(np.mean(np.abs(builtins - y)))

    from sklearn.model_selection import KFold
    import torch

    n_splits = min(5, len(x))
    kf = KFold(n_splits=n_splits, shuffle=True, random_state=42)
    oof_preds = np.zeros_like(y)
    for tr_idx, va_idx in kf.split(x):
        m = train_fold(x[tr_idx], y[tr_idx], x[va_idx], y[va_idx])
        with torch.no_grad():
            oof_preds[va_idx] = m(torch.tensor(x[va_idx], dtype=torch.float32)).numpy()

    cv_mae = float(np.mean(np.abs(oof_preds - y)))
    print(f"Examples:         {len(x)}")
    print(f"Built-in MAE:     {builtin_mae:.4f}")
    print(f"{n_splits}-fold CV MAE:   {cv_mae:.4f}")

    final_model = train_fold(x, y)
    export_coreml(final_model, args.out)
    print(f"Saved Core ML model to {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
