# Proposal

## Why

Music mode picks its colors only from the tempo band and a random hue, and it moves brightness only ±15 points with loudness. Two songs at the same tempo look the same whatever their mood, and the light doesn't follow changes inside a song: a quiet bridge, a build, a drop. The user wants the light to follow the song's "vibe" as it changes, and wants to tune that behavior to their own taste.

## What Changes

- **Phase A: mood from audio features (no ML).** Extend the audio analysis with spectral features (major/minor from chroma, spectral centroid, bass/mid/high energy, onset density, and a slow energy trend). Combine them into a continuously updated **mood**: **arousal** (calm to energetic) and **valence** (dark to bright).
- **Mood sets colors and intensity.** Colors come from a palette chosen by the current mood instead of by tempo. How far brightness swings, and around which level, follows arousal. Tempo still sets *when* colors change (the beat grid and the timing bands are unchanged).
- **Builds, drops and breakdowns.** A rising energy trend ramps up saturation and brightness. A drop snaps to the energetic palette on the next beat with a brightness peak. A breakdown slows changes down to long fades.
- **Phase B: personal mood model.** A small on-device audio model (the pretrained musicnn music embedding plus a tiny head) can replace the Phase A formulas as the mood source. The user tunes it themselves:
  - **Tuning window**: while music plays, the user marks moments on a mood pad that previews the resulting color. Each mark stores the moment's derived feature vectors and the label. Audio is never stored.
  - **Training**: a script in the repo trains the head on the exported examples and produces a Core ML model.
  - **Import and switch**: the user imports the trained model and can switch between "my model" and the built-in mood at any time. The app also shows how well each source matches the user's labels.
- The privacy requirement on the audio source is relaxed **only** for derived feature vectors stored when the user explicitly marks a moment in the tuning window. Audio itself is still never recorded, written to disk or sent off the Mac.

## Capabilities

### New Capabilities
- `music-mood-tuning`: labeling moments of music with a mood, keeping and deleting those examples, exporting them, importing a personally trained mood model, and choosing between it and the built-in mood.

### Modified Capabilities
- `music-reactive-lighting`: colors are chosen by mood instead of tempo; brightness follows arousal as well as loudness; new requirements for following mood within a song and for builds, drops and breakdowns; the detecting drift and the song-change glide follow the mood palette; the audio-source privacy rule allows derived features stored in tuning mode. This capability is introduced by `add-music-reactive-mode`, which must be archived before this change.

## Impact

- **Code**: `catLight/Music/` gains new feature extraction next to `SpectralFlux` and `AudioAnalyzer`, a mood estimator layer (feature-based and model-based behind one interface), and a mood-to-palette mapping that replaces the color part of `MusicBands`. `MusicEngine` reads mood in addition to tempo and loudness. A new tuning window is added in `catLight/UI/`, opened from the Modo Música card.
- **Resources**: the pretrained `MSD_musicnn` model from `jordipons/musicnn` (ISC licence; the copyright and permission notice ship with the app) converted to Core ML, about 2 MB at fp16, bundled with the app. YAMNet (Apache-2.0) is the fallback if the conversion fails. Core ML is a system framework, so no third-party code dependency is added.
- **Tooling**: a new `tools/mood-model/` (Python) that trains the head from exported examples and converts it with coremltools. It is developer tooling only and is not shipped in the app.
- **Entitlements**: user-selected file read/write (`com.apple.security.files.user-selected.read-write`) for importing a model and exporting examples through open and save panels.
- **Storage**: labeled examples and the imported model are kept in the app container's Application Support folder.
- **Performance**: the "under about 3% CPU" goal still applies. The Phase A features add a few vDSP operations per hop. The Phase B embedding runs about twice a second on overlapping 3 s windows.
- **Ordering**: depends on `add-music-reactive-mode` (its spec must be archived first, because this change modifies its requirements).
