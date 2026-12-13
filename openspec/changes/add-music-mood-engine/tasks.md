# Tasks

## 1. Groundwork

- [x] 1.1 With music playing, log the tap's RMS at system output volumes 100%, 50% and 20%, and record in `design.md` (Risks, absolute level) whether the tap is before or after the output volume; if after, note the volume-scalar correction that 2.4 must apply
- [x] 1.2 Pick about 10 test songs that cover the four mood quadrants, plus at least two with a clear build/drop and one with a breakdown, and list them with the expected quadrant and timestamps in `catLight/Music/TEST-SONGS.md`; verify each quadrant has at least two songs

## 2. Phase A: audio features and mood

- [x] 2.1 Refactor `SpectralFlux` so the 1024-point FFT runs once per hop and exposes its magnitudes as a shared spectrum; verify the existing beat, tempo and analyzer tests still pass unchanged and a test asserts that flux values are identical before and after the refactor on a recorded synthetic signal
- [x] 2.2 Implement `SpectralFeatures` (centroid, 1 s mean bass/mid/high energy in dB, onset density over 4 s); verify with unit tests: a 100 Hz sine shows bass dominance and a low centroid, white noise a high centroid, and a click track at 4 clicks/s an onset density of about 4
- [x] 2.3 Implement chroma (4096-point FFT every 8 hops, 100 Hz–5 kHz, 12 pitch classes) and `KeyMode` (Krumhansl–Schmuckler over about 12 s, `modeScore` and confidence); verify with synthetic chord sequences: a C major progression gives `modeScore > 0.3`, A minor with a raised leading tone gives `< −0.3`, and noise gives a confidence below 0.2
- [x] 2.4 Implement `EnergyTracker` (absolute dBFS, bass, build progress, drop with 8 s cooldown, breakdown) with thresholds in `MoodTuning.energy`; verify with synthetic signals: an 8 s noise ramp of +1 dB/s reports a build, a +8 dB step with added bass reports exactly one drop, a −8 dB step held 5 s reports a breakdown, and a 2 s burst reports nothing
- [x] 2.5 Implement `Mood`, the `MoodSource` protocol, `FeatureMood` (weights in `MoodTuning.featureWeights`) and `MoodSmoother` (3 s median, about 4 s EMA, drop reset); verify with unit tests for the spec scenarios "Calm minor song", "Loud bright song" and "Short fill ignored", and that a lasting step moves the smoothed mood more than 90% of the way within 10 s
- [x] 2.6 Add `mood` and `energyEvent` to `AnalysisFrame` and wire 2.2–2.5 into `AudioAnalyzer` at 2 Hz; verify with an analyzer test that feeds synthetic calm and energetic segments through the ring buffer and checks the frames' mood signs and events

## 3. Phase A: mood-driven lighting

- [x] 3.1 Implement `MoodPalette` (four anchors from the spec, weighted circular mean, dominant-anchor fallback); verify with unit tests: each quadrant corner returns its anchor's ranges exactly, the wrap ranges (345°–15°) are handled, and two opposite anchors at equal weight fall back to the dominant one instead of an unrelated hue
- [x] 3.2 Remove the color columns from `MusicBands` (keeping timing) and make `MusicEngine` pick colors from `MoodPalette` with the 40° / dominant-anchor glide rule; update `MusicEngineTests` and verify the spec scenarios "Sad ballad is blue", "Aggressive track is red", "Same tempo, different mood", "Verse to chorus" and "Next song is faster and brighter" as engine tests with an injected clock and seeded RNG
- [x] 3.3 Implement the arousal-scaled brightness swing; verify with engine tests for "Chorus is brighter", "Calm song stays steady" and "Quiet passage"
- [x] 3.4 Apply energy events in `MusicEngine` (build ramp, drop snap on the next beat at top brightness, breakdown with at least 4 beats and full fades); verify with engine tests for "Drop after a build", "Breakdown slows the light" and "Build ramps up", including that a drop lands `lead` before the beat
- [x] 3.5 Make the detecting drift use the current mood palette, defaulting to calm-bright; verify with an engine test for "Song just started"
- [x] 3.6 Update `README.md` (music mode section) to describe mood-driven colors and where to tune them (`MoodTuning`); verify the described file and constant names exist

## 4. Phase A check on the real light

- [ ] 4.1 Play the `TEST-SONGS.md` list with the light connected and tune `MoodTuning` until each song lands in its expected quadrant palette and the listed builds, drops and breakdowns are visible; verify by recording the final results per song in `TEST-SONGS.md`
- [ ] 4.2 Check Activity Monitor for 5 minutes of music mode with the built-in mood; verify catLight stays under about 3% CPU

## 5. Phase B: embedding on device

- [ ] 5.1 Create `tools/mood-model/convert_musicnn.py` (with `requirements.txt`): rebuild `MSD_musicnn` in PyTorch, load the checkpoint from `jordipons/musicnn`, check that its 50-tag output matches `musicnn.tagger` on at least three reference clips (max abs error below 1e-3), convert to Core ML at fp16 with `embedding [200]` and `tags [50]` outputs, and write golden vectors (a test waveform, its mel patch, embedding and tags); verify the script produces the `.mlpackage` and golden files, and commit them with the ISC notice. If the match check can't pass, switch to the YAMNet fallback (design D6), record the outcome in D6, and do 5.2–5.3 for YAMNet instead
- [x] 5.2 Implement the 16 kHz resampler and the musicnn mel front end in Swift (vDSP: 512-point STFT, 256 hop, 96 Slaney mel bands, `log10(10000·x + 1)`, 187-frame patches every 0.5 s); verify with a parity test against the golden mel patch (max abs error below 1e-3)
- [x] 5.3 Bundle the musicnn model with its ISC notice (also shown in the app's acknowledgements) and implement `EmbeddingProvider` (the latest patch's embedding and tags, runs at 2 Hz only when requested); verify with a parity test against the golden embedding (cosine similarity above 0.99), a test that no inference runs while nothing requests embeddings, and a logged average inference time on this Mac
- [x] 5.4 Implement `ModelMood` (loads a head, predicts from the embedding) and automatic fallback to `FeatureMood` on load or prediction failure; verify with a committed tiny fixture head (from 7.1) that the predictions match Python's, and a test that a missing model falls back and reports why

## 6. Phase B: examples

- [x] 6.1 Implement `MoodExampleStore` (JSON Lines in Application Support, record format from design D7, add / undo last / delete all, survives relaunch); verify with unit tests against a temporary directory, including "Undo a wrong mark" and "Delete all"
- [x] 6.2 Add `com.apple.security.files.user-selected.read-write` to `catLight.entitlements` and implement export through `NSSavePanel`; verify `codesign -d --entitlements -` shows it and an exported file round-trips through the store's parser
- [x] 6.3 Verify the privacy rule: add a test that runs the analyzer and engine with music for a simulated hour without marks and asserts nothing is written under Application Support (spec: "Nothing stored without a mark")

## 7. Training tool

- [x] 7.1 Create `tools/mood-model/train.py`: load examples, standardize, train the MLP head (early stopping), report 5-fold CV mean absolute error next to the stored built-in error, convert with coremltools and add `embeddingId` and schema-version metadata; also add `--fixture` to emit the tiny deterministic head used by 5.4; verify on a synthetic examples file that it trains, reports both errors and writes a model the app accepts
- [x] 7.2 Write `tools/mood-model/README.md` covering setup, export from the app, training, reading the CV report and importing; verify by following it end to end on a real export

## 8. Import, switching and comparison

- [x] 8.1 Implement model import (`NSOpenPanel`, compile, validate names, shapes and `embeddingId`, zero-vector prediction, atomic copy to Application Support); verify with tests for "Valid model" using the fixture and "Wrong file" using an incompatible Core ML model and a non-model file
- [x] 8.2 Implement the persisted mood-source choice and live switching in `MusicModeController`; verify with tests for "Switch while playing" (the change shows within 2 s, the tick never stops) and "Model removed"
- [x] 8.3 Implement the comparison (built-in error over all examples; model error on held-out marks made after import once there are at least 20, and over all examples); verify with unit tests on a constructed example set with known errors

## 9. Tuning window

- [x] 9.1 Add the "Ajustar" action to the Modo Música card while the mode is on, opening (and focusing) the tuning window; verify with a snapshot test of the card and an `AppModelTests` case for "Open the tuning window"
- [x] 9.2 Build the window: mood pad gradient from `MoodPalette`, live mood marker, click-to-mark (refused while waiting for music), count, Desfazer / Exportar / Apagar tudo, source picker, import and comparison numbers, all in Portuguese; verify with snapshot tests (empty, with examples, with a model, waiting for music) and tests for "Mark a calm moment", "Nothing playing" and "Pad previews colors"

## 10. End-to-end checks

- [ ] 10.1 Mark at least 150 moments across the test songs, export, train, import and switch to "Meu modelo"; verify the CV report and the in-app held-out comparison are recorded in `tools/mood-model/README.md` (or a results note) and that the light follows the personal model on the test songs
- [ ] 10.2 Check Activity Monitor for 5 minutes with "Meu modelo" and the tuning window open; verify catLight stays under about 3% CPU and that closing the window with the built-in source selected stops embedding inference

## Workflow follow-up

- Archive `add-music-reactive-mode` (and the changes it must follow) before archiving this change, because the `music-reactive-lighting` delta modifies requirements that change introduces.
