# Design

## Context

See proposal.md (Why) and `specs/music-reactive-lighting/spec.md` for the behavior. Relevant current state:

- Every user intent goes through `AppModel.send(_:)`. It builds one `DPMap` per target light with `LightIntents`, updates the displayed state optimistically, yields the patch to an outbox consumed by `DeviceManager.setDesired(_:for:)`, and schedules a debounced config save.
- `DeviceConnection` coalesces desired DPs (latest value wins), sends at most one CONTROL frame per `sendInterval` (80 ms), and waits for each send to complete before the next one. Throughput is therefore one frame per max(80 ms, round-trip). Stale desires older than 60 s are dropped on reconnect.
- Scenes are a constant table, and the active scene is derived by matching the current state. Nothing in the app runs over time yet: this is the first continuously running feature.
- The app is sandboxed, targets macOS 14.0, uses Swift 6 strict concurrency, and injects clocks for deterministic tests.

## Goals / Non-Goals

**Goals:**
- Analysis and the color/timing engine are pure, deterministic and unit-testable with synthetic audio, an injected clock and a seeded random generator, just like the connection layer.
- Low overhead: under about 3% CPU while the mode runs, and no audio work at all while it is off.
- No new third-party dependencies.

**Non-Goals:**
- Choosing a single app as the source, user palettes, and a tempo-nudge control. These are possible later additions that the design keeps room for, but they are not built now.
- Frequency-band effects (bass = red, and so on), beat-perfect sync at the millisecond level, or using song metadata.
- Persisting the mode across app launches.

## Decisions

### D1. Capture with a Core Audio process tap (macOS 14.2+)
A global `CATapDescription` that taps all processes except catLight's own, with its output muted only for the copy (the user still hears the music normally). The tap is wrapped in a private aggregate device whose IOProc receives the mixed output. The IOProc runs on the real-time audio thread: it downmixes to mono and copies samples into a preallocated lock-free ring buffer, with no allocation, locks or Swift concurrency there.

- Info.plist gets `NSAudioCaptureUsageDescription`. Raise `MACOSX_DEPLOYMENT_TARGET` to 14.2 for the app target only; the `TuyaLocal` package keeps its own minimum.
- The tap and the aggregate device are created when the mode starts and destroyed when it stops, so nothing captures audio while the mode is off.

Alternatives considered:
- **ScreenCaptureKit audio**: requires the Screen Recording permission, which is disproportionate and alarming for a light app.
- **Microphone**: hears room noise and voices, and doesn't work with headphones. Rejected by the user.
- **Virtual loopback driver (BlackHole)**: requires a separate install and changes the user's audio routing.
- **Streaming-service APIs**: Spotify's audio-features (tempo) endpoint is closed to new apps, and Apple Music exposes no tempo.

### D2. Beat analysis: spectral-flux onsets + autocorrelation tempo + phase tracking
An `AudioAnalyzer` runs off the audio thread (a dedicated serial task). Every hop, it pulls from the ring buffer and produces an `AnalysisFrame { time, tempoBPM?, beatPhase, nextBeatTime?, loudness, isSilent }`.

- **Onset envelope**: 1024-sample Hann window with a 512-sample hop, so about 86 frames per second at 44.1 kHz. vDSP FFT, log-compressed magnitudes, and half-wave-rectified spectral flux.
- **Tempo**: autocorrelation of the onset envelope over a sliding window of about 8 s, recomputed about twice a second. A log-normal tempo prior centered near 110 BPM picks between double and half candidates. The result is then folded into 70–160 BPM and smoothed with a median of recent estimates.
- **Beat phase**: a phase-locked comb or oscillator follows the onset peaks at the current period and predicts `nextBeatTime`. The prediction is what lets changes be sent slightly ahead of the beat (D4).
- **Loudness**: RMS in dBFS with an attack/release envelope (fast attack, about 1 s release), normalized against a running 10 s range so quiet and loud masters both use the full ±15 range.
- **Silence**: RMS below −60 dBFS for 2 s.

Alternatives considered: aubio and Essentia have good beat trackers but are GPL/AGPL, which is unsuitable to embed. SoundAnalysis and ShazamKit don't expose tempo. Our own implementation is about 400 lines and testable against synthetic click tracks at known BPMs.

### D3. `MusicEngine`: a pure state machine from analysis frames to light targets
A `MusicEngine` value type takes `AnalysisFrame`s plus the current time and returns `MusicOutput { hsv, brightnessPercent, sendAt }`. It has no I/O and gets an injected clock and RNG.

```
            no audio 2s              tempo found
 Detecting ------------> Silent <------------ Playing(band)
     |  ^                  |  audio resumes      ^   |
     |  +------------------+                     |   | band change held 4s
     +---- tempo found --------------------------+   v
                                              Gliding(3s) --> Playing(newBand)
```

- **Bands** are a single table holding the thresholds, beats per color, fade fraction, hue range and saturation range (spec: Tempo sets change timing / Tempo sets the colors). The table is the only place to tune.
- **Hysteresis**: there is a candidate band plus a timer. The band switches only after the tempo has stayed in the candidate band for 4 s.
- **Color picking**: the next hue is drawn uniformly inside the band's range, at a minimum distance from the previous hue. The distance is small (about 8°) in slow bands and about 40% of the range in fast bands. Ranges that wrap (330°–15°) are handled as circular intervals.
- **Fades** interpolate in HSV along the shorter hue arc. They are sampled at 10 Hz (100 ms, above the 80 ms send interval) so the connection always has headroom.
- **Glide**: on a band switch, a 3 s fade from the current color to the first color of the new band.
- **Detecting**: a slow drift through the slowest band (one change every 4 s, fully faded). **Silent**: hold the hue and apply −20% brightness.

### D4. Output through the existing connection path, with beat lead
A `MusicModeController` (`@MainActor`) owns the capture, analyzer and engine. It ticks on a 10 Hz timer for fades and at the scheduled snap times for beats, then calls a new `AppModel` path, `applyMusicFrame`. That path builds color patches with `LightIntents` and yields them to the same outbox, but it does **not** end the music mode and does **not** schedule a config save on every tick (only once when the mode stops).

- **Beat lead**: snaps are scheduled at `nextBeatTime − lead`. The lead starts at 60 ms and is adapted from the measured send-to-ack time (an EMA of `setDPs` duration exposed by the connection).
- **No backlog** (spec: Light goes offline) comes for free from latest-wins coalescing: a reconnecting light receives only the current desire.
- **Sync** (spec: Multiple lights in sync): one engine output is fanned out to every target light in the same tick, through `setDesired(_:for:)`.

### D5. Music datapoint when the light has one
Many v2 lights (category `dj`) expose DP 27 `music_data`. The Smart Life app uses it for its own music mode: it accepts fast updates, isn't persisted to flash, and some firmwares support a jump/gradient flag. At mode start, if the light's reported DPs include 27, the mode sets `work_mode = "music"` and sends DP 27. Otherwise it sends `work_mode = "colour"` and DP 24 `colour_data`, just like the color wheel.

- When the mode stops on DP 27, the final color is written once to DP 24 with `work_mode = "colour"`, so the light and the Luz tab agree on a normal color state.
- The exact DP 27 string format is confirmed against tinytuya's notes and the real light in the spike (task 1.x). If the format can't be confirmed, DP 24 is used for every light.

Alternative: always use DP 24. It's simpler, but frequent writes may wear the bulb's flash on firmware that persists the color, and some firmware fades on its own between `colour_data` writes, which would smear our snaps.

### D6. AppModel integration
- `AppModel` gains `musicMode: MusicModeStatus?` (`.detecting`, `.playing(bpm)`, `.silent`, `.permissionNeeded`) for the card, and `toggleMusicMode()`.
- The existing `send(_:)` first calls `stopMusicMode()` when the mode is on (spec: Other changes end the mode). The user's intent is then applied as usual.
- On start, the mode records the base brightness from the current state, and powers the light on if it is off.
- `activeSceneID` returns nil while the mode is on, so the scene highlight doesn't flicker as colors pass through scene-like values.
- The Luz tab displays the state set optimistically by the music frames. UI updates follow the 10 Hz ticks at most, which SwiftUI handles fine. The colour wheel cursor moving with the music is acceptable and even nice.
- The controller lives in `AppModel` and doesn't depend on the popover. It is torn down on app termination, and on sleep (`systemDidWake` re-creates the tap if the mode is still on).

### D7. Permission handling
There is no public preflight API for the audio-capture permission. macOS prompts when the tap is first created.

- If tap or aggregate creation fails with a permission-type error, or the tap delivers only exact digital zeros while the default output device is running, the card shows `.permissionNeeded` with a button that opens System Settings › Privacy & Security.
- A "not permitted" and a "nothing is playing" state can look alike (both are silence). Only a hard failure, or digital zeros while another app is known to be playing, maps to `.permissionNeeded`. Everything else is shown as "waiting for music". The spike confirms which signal macOS actually provides.

### D8. Menu bar icon tinted with the light color
Today `StatusItemImage.make(glyph:dot:)` draws the cat in the menu bar's text color plus a 6 pt dot in `AppModel.indicatorColor` (gray when off or offline). `indicatorColor` already returns the hue and saturation at full brightness in color mode and the Kelvin tone in white mode. It's exactly the tint we want, so it's reused unchanged.

- **On:** `make(tint:)` fills the whole glyph (cat body and bulb caps) with the tint, keeps the cut-outs (eyes, mouth, whiskers) transparent, and draws no dot. The image is not a template.
- **Off or offline (`tint == nil`):** the glyph is drawn at 50% alpha into a **template** image. macOS then renders it in the menu bar's own text color (light or dark menu bar, tinted menu bars), and the reduced opacity reads as "inactive". Reduced opacity is used so a cool-white light (an almost white tint) can't be confused with "off" on a dark menu bar.
- **Contrast:** on a light menu bar, a very light tint (relative luminance > 0.8, such as pale yellow or cool white) gets a 0.75 pt outline in the text color at 35% opacity so the cat stays visible. The dark menu bar needs no outline, because tints are always at full brightness.
- **Music mode sync:** the icon is redrawn from `displayState`, which `applyMusicFrame` updates at the moment a frame is queued for the lights. Fades therefore update the icon at the 10 Hz tick, and snaps on the beat. Because snaps are queued `lead` ms before the beat to make up for the network delay, the icon and the bulb change together. The existing `withObservationTracking` loop in `StatusItemController` already redraws on `indicatorColor` changes. Redrawing an 18 pt image 10 times a second is negligible.
- The accessibility value stays "luz acesa" / "luz apagada ou offline".

Alternative considered: keep the template cat and tint only a larger dot. That was rejected by the user, who wants the cat itself to carry the color.

## Risks / Trade-offs

- **[Process taps in the App Sandbox]** Not yet verified whether taps work sandboxed or need an extra entitlement. → First spike task. If taps are impossible in the sandbox, decide with the user between dropping the sandbox and another approach before building more.
- **[Light can't sustain 10 updates/s]** Cheap bulbs may stutter or drop frames. → Measure in the spike. If needed, lower the fade sample rate (6–8 Hz) or lengthen slow-band fades. DP 27 may also help.
- **[Wrong tempo octave]** Ballads with busy hi-hats read as double time. → Tempo prior + 70–160 folding + loudness tie-breaker. Keep a list of test songs and tune the band table, which is a single constant.
- **[Indistinguishable permission denial vs. silence]** → D7 heuristics. Worst case, the card says "waiting for music" when the permission is denied, with a hint to check Privacy settings after 10 s of silence while the mode is on.
- **[Notification sounds, calls and videos also move the lights]** This is inherent to whole-system capture. → Accepted. A single-app source can be added later by building the tap with specific process IDs.
- **[Latency]** Beats can land late by the network round-trip. → Beat lead (D4). Perfect sync is a non-goal.
- **[Colored icon readability]** Some tints have low contrast against some menu bars and wallpapers. → D8 outline for light tints. Check the snapshots in both appearances.
- **[Spec ordering]** The `menubar-app` delta modifies a requirement that only exists once `add-macos-menubar-light-controller` is archived. → Archive that change, and `fix-tab-bar-hit-area`, before this one. `openspec validate` already flags this.
- **[Raising the minimum to macOS 14.2]** → Negligible for the single-user deployment. Called out as BREAKING in the proposal.

## Migration Plan

Raise the app target to macOS 14.2 and add the Info.plist key. There's no data migration: music mode adds no persisted config. Rollback means removing the card and controller; the lights are left in a normal color state when the mode stops.

## Open Questions

- The DP 27 payload format on the user's Positivo light, and whether it reports DP 27 at all. This only selects between D5's two paths.
- The light's real send-to-ack latency, which sets the initial beat lead.
