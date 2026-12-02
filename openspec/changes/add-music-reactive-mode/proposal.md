# Proposal

## Why

catLight can only set static states (colors, white temperatures, scenes). The user wants the lights to follow the music playing on the Mac: slow, warm, flowing color changes for slow songs and fast, vivid, beat-locked changes for fast ones, without having to pick anything per song.

## What Changes

- New **Modo Música** card in the Cenas tab that starts and stops a music-reactive mode for the selected light(s).
- The app listens to the audio output of the whole Mac (any player: Spotify, Apple Music, browsers) using the macOS 14.2+ Core Audio process tap. It does not use the microphone or any streaming-service API.
- The app estimates the song's tempo (BPM) and beat timing on-device and adapts to it continuously:
  - **Timing**: tempo picks how often the color changes (every 4, 2 or 1 beats) and how much of each interval is a fade versus a snap.
  - **Color**: tempo picks the color region and saturation (warm and soft for slow songs, cool and vivid for fast ones), with variation inside that region.
  - **Brightness**: loudness gently modulates brightness around the user's chosen level.
- Defined behavior while tempo is still being detected, during silence or pause, and when the song changes.
- The mode ends when the user taps the card again or changes the light in any other way.
- **Menu bar icon**: the status dot next to the cat is removed. The cat itself is drawn in the active light's color (dimmed when the light is off or offline). In music mode the cat changes color together with the light, beat for beat.
- **BREAKING (platform)**: minimum macOS rises from 14.0 to 14.2, the first version with process taps.
- New one-time macOS permission prompt for capturing audio from other apps.

## Capabilities

### New Capabilities
- `music-reactive-lighting`: listening to the Mac's audio output, deriving tempo, beats and loudness, and driving the lights' color, timing and brightness from them while the music mode is active, including start, stop, permission and silence behavior.

### Modified Capabilities
- `menubar-app`: the menu bar icon loses its status dot and the cat is tinted with the light's color. This capability is introduced by the in-flight change `add-macos-menubar-light-controller`, which must be archived before this change, since this delta modifies its "Menu bar only presence" requirement.

## Impact

- **Menu bar icon (`catLight/Shell/StatusItemController.swift`, `catLight/UI/CatBulb.swift`)**: icon drawing changes from "label-color cat + colored dot" to "tinted cat, no dot"; the snapshot tests for the icon change accordingly.
- **App target (`catLight/`)**: new audio capture, beat-analysis and music-mode engine components; `AppModel` gains start/stop music mode and ends it on any other light intent; `ScenesTab` gets the Modo Música card.
- **`TuyaLocal` package**: possibly an intent and DP mapping for the light's music datapoint (DP 27 on v2 lights) if the real light supports it; otherwise the existing color patches are reused.
- **Connection layer**: sustained update rates of up to about 10 changes per second for slow fades, within the existing 80 ms send coalescing.
- **Build settings / Info.plist / entitlements**: deployment target 14.2, `NSAudioCaptureUsageDescription`, and any sandbox entitlement process taps need.
- **Privacy**: audio is analyzed in memory only and never recorded, stored or sent anywhere.
- **Dependencies**: none new; uses Core Audio, AVFAudio and Accelerate (vDSP) from the SDK.
