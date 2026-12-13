# Design

## Context

See proposal.md (Why) and the two spec deltas for the behavior. Relevant current state, from `add-music-reactive-mode`:

- `AudioAnalyzer` produces one `AnalysisFrame` per 512-sample hop (about 86/s). The frame holds the tempo, the next beat time, loudness and silence. `SpectralFlux` computes a 1024-point FFT per hop but keeps the magnitudes to itself.
- `LoudnessTracker` normalizes loudness against the last 10 s. That's good for brightness, but it erases absolute energy, so it can't show a build or a breakdown.
- `MusicEngine` is a pure state machine with an injected clock and a seeded RNG. Colors come from `MusicBands.table[index(forBPM:)]`, which is the same table that sets timing.
- Design constraints carried over: deterministic, unit-testable pieces; under about 3% CPU; no third-party code dependencies; no audio work while the mode is off.

## Goals / Non-Goals

**Goals:**
- One mood interface with interchangeable sources (built-in formulas, personal model), so Phase A ships alone and Phase B plugs in without touching the engine again.
- All tunable numbers (feature weights, palette anchors, smoothing, build/drop thresholds) live in one place, like `MusicBands` today.
- The personal model's examples must not depend on raw audio, so training never needs audio files.

**Non-Goals:**
- Training inside the app. The first version uses an external script (D7); in-app training may come later.
- Fitting the Phase A formula weights from the user's labels. The exported data allows it later, but the app doesn't import weights.
- Genre or song recognition, and per-song memory.
- Changing the timing bands, apart from the breakdown override.

## Decisions

### D1. Pipeline shape

```
 ring buffer --> AudioAnalyzer (per hop) ------------------------------------+
                  |  Spectrum (1024 FFT, shared)                             |
                  |    +--> SpectralFlux --> BeatTracker --> tempo, beat     |
                  |    +--> SpectralFeatures: centroid, bass/mid/high,       |
                  |                           onset density                  |
                  |  Chroma (4096 FFT every 8 hops) --> KeyMode (major/minor)|
                  |  EnergyTracker (absolute dB) --> build/drop/breakdown    |
                  |                                                          v
                  +--> MoodSource (2 Hz) ----> MoodSmoother -------> AnalysisFrame
                        - FeatureMood (A)        median 3 s +         { ..., mood,
                        - ModelMood   (B)        EMA ~4 s               energyEvent }
                                                                         |
                                                                         v
                                              MusicEngine: palette = MoodPalette(mood)
                                                           timing  = MusicBands (tempo)
```

`SpectralFlux` is refactored so the FFT runs once per hop and its magnitudes feed both the flux and the new features. `AnalysisFrame` gains `mood: Mood?` (arousal and valence in −1...1) and `energyEvent: EnergyEvent` (`.none`, `.build(progress)`, `.drop`, `.breakdown`).

### D2. Phase A features and formulas
- **Spectral, per hop, from the shared spectrum:** the centroid, and energy in the bass (< 150 Hz), mid (150 Hz–2 kHz) and high (> 4 kHz) bands, each tracked as a 1 s mean in dB.
- **Onset density:** onset peaks per second over the last 4 s, taken from the flux the beat tracker already uses.
- **Chroma:** a 4096-point FFT (about 10.8 Hz resolution) every 8 hops, folded into 12 pitch classes over 100 Hz–5 kHz. Mode comes from correlating the chroma, accumulated over about 12 s, with the Krumhansl–Schmuckler major and minor profiles across all 24 keys. `modeScore` is the best major correlation minus the best minor one, in −1...1, along with a confidence value.
- **Absolute energy:** RMS in dBFS with no per-song normalization, used by both arousal and the energy events.
- **Formulas:** each feature is mapped to −1...1 through fixed ranges, not per-song ones, so that songs can be compared with each other. Then:
  - `arousal = clamp(Σ wᵢ·fᵢ)` over absolute energy, onset density, tempo, bass energy and centroid
  - `valence = clamp(Σ vᵢ·fᵢ)` over `modeScore × confidence`, centroid and a small tempo term
  - The weights are one constant table, `MoodTuning.featureWeights`.

Alternatives considered: a valence-arousal model only (that's Phase B and needs data first); per-song normalization (it makes every song look "average", which defeats the point).

### D3. Mood smoothing
Raw mood is computed at 2 Hz. A median over the last 3 s rejects fills shorter than 3 s (spec: Short fill ignored). An EMA with a time constant of about 4 s then gives lasting changes a 63% move in about 4 s and more than 90% in about 10 s (spec: within 10 seconds). Drops bypass the smoother (D5).

### D4. Mood to palette
`MoodPalette` holds the four anchors from the spec. For a mood point, each anchor gets a weight from its distance to the quadrant corner. The hue center is the weighted circular mean of the anchors' hue centers. The span and the saturation range are weighted averages. If the circular-mean vector is short (< 0.3, meaning the anchors are opposite and cancel out), the dominant anchor's palette is used instead, so blends never land on a muddy hue that no anchor asked for.

The engine keeps picking colors with the existing rules: random within the palette, minimum hue step, beat timing from `MusicBands`. The color columns of `MusicBands` are removed; the timing columns stay. A glide (3 s) starts when the palette center moves more than 40° from the palette the current interval began with, or when the dominant anchor changes.

**Brightness:** `swing = 5 + 25 × (arousal + 1) / 2` points around the base brightness, modulated by normalized loudness as today, clamped to 10–100%.

### D5. Builds, drops, breakdowns
`EnergyTracker` works on absolute energy and bass:
- **Build:** the 1 s mean level rises by at least 0.75 dB/s, fitted over the last 4–8 s, with high-band energy also rising. It reports a progress value from 0 to 1. The engine scales saturation toward the top of the palette range and adds up to +swing/2 brightness.
- **Drop:** short-term level (0.5 s) at least 4 dB above the previous 4 s mean, together with a bass rise of at least 6 dB. There's an 8 s cooldown. The engine plans a snap on the next beat (with the normal lead) to the energetic side of the palette, brightness at base + swing for one beat, and resets the mood EMA toward the raw value.
- **Breakdown:** the 4 s mean at least 6 dB below the previous 16 s mean, held for 4 s. It ends when the level is back within 3 dB. The engine forces at least 4 beats per color with a fade fraction of 1.0.

All thresholds live in `MoodTuning.energy`. They are starting points, to be tuned against the test songs.

### D6. Phase B mood model: frozen embedding plus a personal head
- **Embedding:** `MSD_musicnn` from `jordipons/musicnn` (ISC licence). It has about 0.8 M parameters and was trained on Million Song Dataset tags, which include mood tags (happy, sad, chill, mellow, party). The input is a 3 s patch at 16 kHz. The 200-dimension penultimate layer is the embedding. The ISC copyright and permission notice ships with the app (in About/Acknowledgements and next to the model).
- **Conversion:** the checkpoints are TensorFlow 1 files, and Core ML conversion of TF1 graphs needs an old toolchain. Instead, `convert_musicnn.py` rebuilds the musicnn architecture in PyTorch and loads the checkpoint weights with `tf.train.load_checkpoint`. It then checks that the PyTorch version reproduces the original tagger's 50-tag output on reference clips, and converts with coremltools at fp16 (about 2 MB). The converted model returns both the embedding and the 50 tag scores.
- **Front end in Swift:** resample to 16 kHz with `AVAudioConverter` on the analysis task, then compute a 512-point STFT with a 256-sample hop and 96 mel bands (librosa's Slaney scale and normalisation), compressed with `log10(10000·x + 1)`. A patch is 187 frames, which is 3 s. Patches overlap, with a new one every 0.5 s. A golden-vector test checks the front end against the Python reference.
- **Head:** the user's model takes the latest patch's embedding (`embedding`, Float32 [200]) and returns `mood` (Float32 [2], tanh-bounded). A typical head is 200 → 32 → 2.
- **When the embedding runs:** only when the mood source is "Meu modelo" or the tuning window is open, at 2 Hz. Otherwise it costs nothing.
- **Fallback:** if the model fails to load or predict, the source switches to `FeatureMood` and the window shows why (spec: Model removed).
- **Conversion fallback:** if the PyTorch port can't match the original tagger (task 5.1), use YAMNet (Apache-2.0, 1024-dimension embedding per 0.96 s) instead. The head interface stays the same apart from the input size, which `embeddingId` records. Note the outcome in this section.

Alternatives considered:
- **The Essentia-hosted musicnn models and mood heads:** these are CC BY-NC-ND, which forbids derivatives. The original repo's checkpoints are ISC, so those are used instead.
- **YAMNet as the main choice:** easier to convert, but it's trained on general sound events rather than music, and it's 4–5 times larger. It's kept as the fallback.
- **Training a small CNN from scratch:** needs far more labels than one person can make.
- **Apple's built-in SoundAnalysis classifier:** no embeddings and no mood output.

### D7. Personal tuning loop

```
  [Tuning window]                 [tools/mood-model]                [Tuning window]
  play music, click pad  --->  export examples.jsonl  --->  train.py --> MoodHead.mlpackage
  (stores features+label)       (Save panel)                 k-fold CV report vs built-in
                                                                         |
            "Meu modelo" <--- compile + validate <--- Import (Open panel) <---+
```

- **Example record (JSON Lines, about 1.5 KB each):**
  - `id`, `markedAt`
  - `label {arousal, valence}`
  - `embedding [200]`: from the latest 3 s patch
  - `tags [50]`: musicnn's tag scores, for experiments in `train.py`
  - `features {…}`: the Phase A feature vector
  - `builtinMood {arousal, valence}`: what the built-in source said
  - `embeddingId: "msd-musicnn-v1"`

  The records are stored in `Application Support/catLight/mood-examples.jsonl`. Undo removes the last line; delete-all removes the file. The embedding runs while the window is open, so a mark is instant.
- **`train.py`:**
  - Loads the examples and standardizes the inputs.
  - Trains the head (a PyTorch MLP with weight decay and early stopping).
  - Reports 5-fold cross-validated mean absolute error next to the error of the stored `builtinMood`.
  - Converts with coremltools and adds metadata: `catLight.mood.embeddingId = msd-musicnn-v1` and the input/output schema version.
  - `convert_musicnn.py` builds the bundled embedding model and the golden vectors. It's run once and its output is committed.
- **Import:** `NSOpenPanel`, then `MLModel.compileModel(at:)`, then validation of the input and output names, shapes and `embeddingId` metadata, with a test prediction on a zero vector. The compiled `.mlmodelc` is copied to `Application Support/catLight/MoodHead.mlmodelc`, replacing the previous one atomically.
- **Compare (spec: Compare mood sources):** mean absolute error over all examples for the built-in source, using the stored `builtinMood`. For "Meu modelo", the error is shown separately on examples marked **after** the import (held out, once there are at least 20) and on all examples (which flatters the model). That way training-set error isn't mistaken for real accuracy.
- **Entitlements:** `com.apple.security.files.user-selected.read-write` for the open and save panels.

Alternative considered: training in the app with CreateMLComponents (a fully connected regressor on the stored embeddings). It's a nicer loop, but there's less control over the model and evaluation, and its availability in a sandboxed app is unverified. Deferred (Non-Goals).

### D8. UI
- The Modo Música card gets an "Ajustar" button while the mode is on. It opens a standalone `NSWindow` hosting SwiftUI; the popover is too small, and the window has to stay open while the user listens.
- The window holds:
  - the mood pad, a 2D gradient rendered from `MoodPalette` with a live marker
  - the example count and the Desfazer, Exportar and Apagar tudo actions
  - the source picker (Integrado / Meu modelo) and the import button
  - the comparison numbers
- It's labeled in Portuguese, like the rest of the UI.
- The app activates when the window opens, which a menu-bar-only (LSUIElement) app needs to take focus.

## Risks / Trade-offs

- **[Major/minor detection is weak]** Relative keys share their pitches, and chroma is noisy on dense mixes, so valence from Phase A will often be wrong. → Valence also uses the centroid, mode is weighted by its confidence, and Phase B exists for this reason. The tuning loop's comparison shows whether B actually wins.
- **[Absolute-level features depend on mastering and system volume]** → Verified in task 1.1 with music playing: tap RMS was 0.1074 (−19.38 dBFS) at 100% output volume, 0.1030 (−19.75 dBFS) at 50%, and 0.0978 (−20.20 dBFS) at 20%. The Core Audio process tap is **before** the system output volume, so no volume-scalar correction is needed in `EnergyTracker` (task 2.4). Mastering differences remain, and fixed ranges are tuned to modern masters. Accepted.
- **[Porting musicnn to PyTorch]** Its first layers use filters of unusual shapes, plus batch norm, so the PyTorch port can drift from the original. → `convert_musicnn.py` compares its tag output with the original `musicnn.tagger` on reference clips and fails if they don't match. YAMNet is the fallback (D6).
- **[musicnn's tags aren't valence/arousal]** → The head learns the mapping from your labels. If cross-validated error doesn't beat the built-in source with about 200 labels, try the 50 tag scores as inputs too (they're stored), or revisit the embedding choice in an update to this design.
- **[Front-end mismatch between Swift and Python]** This would make the embeddings wrong without any visible error. → A golden-vector parity test on log-mel and embedding output, with tolerances.
- **[Labeling fatigue]** A useful head needs about 150–300 marks over 20 or more songs. → Marking is one click, and the count is shown.
- **[CPU]** One musicnn patch per 0.5 s is small for the Neural Engine, but the first layers on 187×96 inputs aren't free. → It runs only when needed (D6). Task 5.3 measures inference time, and the 3% check in the tasks covers both sources.
- **[Reacting later]** 3 s patches make the model see changes up to 3 s late. → Mood is smoothed over about 4 s anyway, and drops come from `EnergyTracker`, not from the model.
- **[Flicker from mood noise]** → The median plus EMA, the 40° glide threshold, and drops as the only snaps outside the beat plan.
- **[Spec ordering]** This change modifies `music-reactive-lighting`, which `add-music-reactive-mode` introduces. → Archive that change, and the ones it depends on, first.

## Migration Plan

There is no data migration. Phase A replaces the tempo-based colors outright; rollback means restoring the color columns of `MusicBands`. Phase B adds files under Application Support only when the user marks moments or imports a model. Deleting them returns the app to the built-in mood.

## Open Questions

- The final anchor hues, feature weights and energy thresholds. They are tuned against the test songs during the tasks and live in `MoodTuning`, so changing them doesn't affect the specs.
- Whether musicnn's own mood tags (happy, sad, chill, mellow, party), mapped to valence/arousal, make a better zero-label starting point for "Meu modelo" than the built-in formulas. This can be tried in `train.py` without changing the app.
