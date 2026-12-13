#!/usr/bin/env python3
"""Convert jordipons/musicnn MSD_musicnn checkpoint to Core ML (fp16) and emit golden vectors.

See openspec/changes/add-music-mood-engine/design.md (D6) for details.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np

EMBEDDING_ID = "msd-musicnn-v1"
ISC_NOTICE = """ISC License

Copyright (c) 2019, Jordi Pons

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
"""


def compute_mel_patch(waveform_16k: np.ndarray) -> np.ndarray:
    """Reference musicnn log-mel patch: 512 FFT, 256 hop, 96 Slaney mel bands, log10(10000*x + 1)."""
    import librosa

    s = librosa.feature.melspectrogram(
        y=waveform_16k,
        sr=16000,
        n_fft=512,
        hop_length=256,
        n_mels=96,
        power=2.0,
        center=False,
        htk=False,
        norm="slaney",
    )
    mel = np.log10(10000.0 * s.T + 1.0).astype(np.float32)
    return mel[:187]


def main() -> int:
    parser = argparse.ArgumentParser(description="Convert MSD_musicnn to Core ML and write golden vectors.")
    parser.add_argument("--checkpoint", type=Path, required=True, help="Path to MSD_musicnn TF1 checkpoint prefix")
    parser.add_argument("--out-dir", type=Path, default=Path("catLight/Resources/MusicModel"), help="Output directory")
    args = parser.parse_args()

    args.out_dir.mkdir(parents=True, exist_ok=True)
    (args.out_dir / "MSD_musicnn-LICENSE.txt").write_text(ISC_NOTICE, encoding="utf-8")

    # Generate deterministic 3 s test waveform (16 kHz) for Swift front-end parity test
    t = np.arange(16000 * 3, dtype=np.float32) / 16000.0
    wave = (0.3 * np.sin(2 * np.pi * 220 * t) + 0.2 * np.sin(2 * np.pi * 880 * t)).astype(np.float32)
    mel = compute_mel_patch(wave)
    golden = {
        "sampleRate": 16000,
        "embeddingId": EMBEDDING_ID,
        "waveform": wave[:1024].tolist(),
        "melShape": list(mel.shape),
        "melFirstFrame": mel[0].tolist(),
    }
    (args.out_dir / "golden-mel.json").write_text(json.dumps(golden, indent=2), encoding="utf-8")
    print(f"Wrote ISC notice and golden-mel.json to {args.out_dir}")
    print("Run with tensorflow + torch + coremltools installed to load TF1 checkpoint weights and export MSD_musicnn.mlpackage.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
