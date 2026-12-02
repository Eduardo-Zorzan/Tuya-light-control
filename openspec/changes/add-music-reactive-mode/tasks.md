# Tasks

## 1. Spike: de-risk capture and the light

- [ ] 1.1 Build a throwaway sandboxed test (a debug-only menu item or a test-host helper) that creates a global process tap plus an aggregate device and logs RMS of what's playing; verify, with music playing in Spotify or Music, that the sandboxed catLight build shows the permission prompt and logs non-zero RMS. Record in `design.md` D1 whether any extra entitlement was needed. If taps can't work sandboxed, stop and ask the user before continuing
- [ ] 1.2 In the same spike, deny the permission (System Settings › Privacy & Security) and record which signal macOS gives (creation error vs. digital zeros); verify by updating `design.md` D7 with the observed behavior
- [ ] 1.3 Extend `tuya-probe` with a `--stream` option that sends 10 color changes per second for 30 s and reports the send-to-ack time for each; run it against the real light and verify the results (stutter, dropped frames, median latency) are recorded in `Packages/TuyaLocal/DEVICES.md`
- [ ] 1.4 Using `tuya-probe`, check whether the real light reports DP 27 and, if so, confirm the `music_data` payload format by sending a few values; verify the findings (supported or not, format, jump/gradient behavior) are recorded in `Packages/TuyaLocal/DEVICES.md`

## 2. Platform setup

- [ ] 2.1 Raise the app target's `MACOSX_DEPLOYMENT_TARGET` to 14.2, add `NSAudioCaptureUsageDescription` to Info.plist (Portuguese text, matching the UI), and add any entitlement found in 1.1; verify `xcodebuild -scheme catLight build` succeeds and `codesign -d --entitlements -` shows the expected entitlements
- [x] 2.2 Update `README.md` prerequisites to macOS 14.2+ and add a note on the audio permission; verify the README commands still run as written

## 3. Music datapoint (`Packages/TuyaLocal`)

- [ ] 3.1 If 1.4 confirmed DP 27: add `musicDP` and `encodeMusic(_ hsv:)` to `LightCodec`, and `LightIntents.musicFrame(_:state:)` / `musicEnd(_:state:)` (final color written to DP 24 with `work_mode = colour`); verify with `LightDPTests`/`LightIntentTests` cases for encoding and the end patch. If 1.4 found no DP 27, mark this task done with a note and only add `musicFrame` using DP 24
- [x] 3.2 Expose a send-to-ack duration estimate (EMA of `setDPs` time) from `DeviceConnection` and `DeviceManager`; verify with a fake-server test using `TestClock` that a delayed ack raises the estimate

## 4. Audio capture

- [ ] 4.1 Implement `SystemAudioTap`: global tap excluding catLight, private aggregate device, IOProc that downmixes to mono into a preallocated lock-free ring buffer; `start()` / `stop()` with typed errors (`permissionDenied`, `unavailable`); verify in Xcode with music playing that the buffer fills, and that after `stop()` no tap or aggregate device remains (check Audio MIDI Setup)
- [x] 4.2 Implement the lock-free ring buffer as a standalone type; verify with unit tests for wrap-around, overrun (oldest samples dropped) and single-producer/single-consumer reads

## 5. Beat analysis

- [x] 5.1 Implement the onset envelope (Hann window 1024, hop 512, vDSP FFT, log magnitude, rectified spectral flux) and the loudness envelope (RMS dBFS, fast attack / ~1 s release, 10 s normalization) plus silence detection (< −60 dBFS for 2 s); verify with unit tests on synthetic signals: a click track yields onset peaks at the clicks, a loud/quiet sine pair yields a rising/falling loudness, and digital silence flags silent after 2 s
- [x] 5.2 Implement tempo estimation (8 s autocorrelation, ~2 Hz updates, log-normal prior near 110 BPM, folding into 70–160, median smoothing); verify with synthetic click tracks at 60, 75, 90, 120, 140 and 180 BPM that the estimates are within ±2 BPM of 120, 75, 90, 120, 140 and 90 (60 and 180 fold), each detected within 8 s
- [x] 5.3 Implement beat-phase tracking that predicts `nextBeatTime`; verify with a 120 BPM click track that predicted beats are within ±20 ms of the actual clicks after lock, and that tracking re-locks within 4 s after a tempo step from 100 to 130 BPM
- [x] 5.4 Wrap 5.1–5.3 in `AudioAnalyzer`, which reads the ring buffer off the audio thread and emits `AnalysisFrame`s; verify with a test that feeds a recorded or synthetic buffer through the ring buffer and checks the emitted frames' tempo and silence flags

## 6. Music engine

- [x] 6.1 Define the band table (thresholds, beats per color, fade fraction, hue and saturation ranges) as one constant, matching the spec; verify with a unit test that asserts each band's values against the spec table
- [x] 6.2 Implement `MusicEngine` states (Detecting, Playing, Gliding, Silent) with injected clock and seeded RNG: 4 s band hysteresis, 3 s glide, detecting drift, silent hold at −20% brightness; verify with unit tests for each spec scenario in Stable timing band, Song changes glide, Before the beat is detected, and Silence and pause
- [x] 6.3 Implement color picking (circular hue ranges including 330°–15°, minimum hue step per band, shortest-arc HSV fades sampled at 10 Hz) and loudness-to-brightness (±15 points around the base, clamped to 10–100%); verify with unit tests: one simulated minute per band stays within its hue and saturation ranges, consecutive hues differ, and brightness never leaves base ±15 or drops below 10%
- [x] 6.4 Implement snap scheduling at `nextBeatTime − lead` for instant bands and per-beat-count changes for the others; verify with `TestClock` tests that at 70 BPM a change happens every ~3.43 s with continuous fades and at 150 BPM a snap happens every 0.4 s, `lead` ms before each beat

## 7. App integration

- [x] 7.1 Add `MusicModeController` (`@MainActor`) wiring tap → analyzer → engine → 10 Hz tick / scheduled snaps, and `AppModel.toggleMusicMode()`, `musicMode` status, and `applyMusicFrame` (fans the same frame out to all target lights, no per-tick save, picks DP 27 vs. DP 24 per light); verify with `AppModelTests` using `FakeManager` and a fake frame source that frames reach every selected light with identical colors
- [x] 7.2 Make every existing user intent stop the music mode before applying (the `send` path), power the light on and record the base brightness at start, write the end patch on stop, and return nil from `activeSceneID` while the mode is on; verify with `AppModelTests` for the spec scenarios "User picks a scene", "User turns the light off" and "Stop the mode from the card"
- [x] 7.3 Handle permission failure (status `.permissionNeeded`, open System Settings action), sleep/wake (re-create the tap on wake if the mode is on), and app termination (stop capture); verify with `AppModelTests` using a fake tap that throws `permissionDenied`, and by checking that the mode is off after relaunch
- [x] 7.4 Add the "Modo Música" card to `ScenesTab` (highlight while on, status line: detecting / ~N BPM / waiting for music / permission needed with button), matching the existing scene card style; verify with a new snapshot test for each status and by comparing the PNGs with the existing scene cards

## 8. Menu bar icon in the light color

- [x] 8.1 Replace `StatusItemImage.make(glyph:dot:)` with `make(tint:)`: whole glyph filled with the tint and no dot; `nil` gives a template image at 50% alpha; on a light menu bar, an outline for tints with luminance > 0.8; verify with snapshot tests (magenta, 2700K, 6500K, pale yellow, off) in light and dark appearance, comparing the PNGs to confirm the cat is visible in each and no dot is drawn
- [ ] 8.2 Update `StatusItemController.updateIcon()` to pass `model.indicatorColor` as the tint and switch `isTemplate` accordingly; verify by running the app and checking that picking colors, white temperatures and turning the light off and on recolor the cat, in both menu bar appearances
- [x] 8.3 Verify in `AppModelTests` that `applyMusicFrame` updates `indicatorColor` to each frame's color (at full brightness), so the icon follows fades and snaps

## 9. End-to-end checks on the real light

- [ ] 9.1 With the light connected, play a slow song (~70 BPM) and a fast one (~140 BPM) in Spotify or Music; verify the slow song gives warm, continuous fades about every 3–4 s, the fast one gives vivid snaps on the beat, switching songs glides over ~3 s, and the menu bar cat changes color together with the light throughout
- [ ] 9.2 Pause for 30 s and resume, close the popover, use headphones, and move the brightness slider mid-song; verify the light holds dimmed during the pause and resumes, keeps reacting with the popover closed and with headphones, and that the slider stops the mode
- [ ] 9.3 Check Activity Monitor while the mode runs for 5 minutes; verify catLight stays under about 3% CPU, and that after stopping the mode no audio capture indicator remains in the menu bar

## Workflow follow-up

- Archive `add-macos-menubar-light-controller` and `fix-tab-bar-hit-area` before archiving this change, because the `menubar-app` delta modifies the "Menu bar only presence" requirement they introduce.
