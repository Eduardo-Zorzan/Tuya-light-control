# Spec Delta

## ADDED Requirements

### Requirement: Mood estimation
While music plays, the mode SHALL continuously estimate the music's mood as two values: arousal (calm to energetic) and valence (dark to bright). Each runs from −1 to 1. The mood SHALL come from the audio itself, never from song metadata, and SHALL be updated at least once per second.

#### Scenario: Calm minor song
- **GIVEN** the music mode is on
- **WHEN** a quiet, slow song in a minor key plays for 15 seconds
- **THEN** the estimated arousal is below 0 and the estimated valence is below 0

#### Scenario: Loud bright song
- **GIVEN** the music mode is on
- **WHEN** a loud, fast song in a major key with bright, dense percussion plays for 15 seconds
- **THEN** the estimated arousal is above 0 and the estimated valence is above 0

### Requirement: Mood sets the colors
Each new color SHALL be picked from a palette set by the current mood, and two consecutive colors SHALL differ in hue. The palette SHALL blend, according to the mood, between four anchors: calm-bright (amber, gold), energetic-bright (magenta, pink), energetic-dark (red, crimson) and calm-dark (teal, deep blue). Each anchor's exact ranges are given in its scenario.

#### Scenario: Happy calm song is amber
- **GIVEN** a song estimated at arousal −0.7 and valence 0.7
- **WHEN** the mode picks colors for one minute
- **THEN** every color has a hue between 25° and 55° and saturation between 50% and 70%

#### Scenario: Party track is magenta
- **GIVEN** a song estimated at arousal 0.8 and valence 0.8
- **WHEN** the mode picks colors for one minute
- **THEN** every color has a hue between 280° and 330° and saturation of at least 90%

#### Scenario: Sad ballad is blue
- **GIVEN** a song estimated at arousal −0.7 and valence −0.6
- **WHEN** the mode picks colors for one minute
- **THEN** every color has a hue between 190° and 240° and saturation between 55% and 75%

#### Scenario: Aggressive track is red
- **GIVEN** a song estimated at arousal 0.8 and valence −0.7
- **WHEN** the mode picks colors for one minute
- **THEN** every color has a hue between 345° and 15° and saturation of at least 95%

#### Scenario: Same tempo, different mood
- **GIVEN** two songs at 120 BPM, one estimated calm and bright and one energetic and dark
- **WHEN** each drives the light for one minute
- **THEN** the first stays in amber/gold and the second in red/crimson, while both change color on the same beat timing

### Requirement: Mood follows changes within a song
The palette SHALL follow lasting mood changes within a song: a section whose mood differs from the previous one SHALL move the palette toward its anchor within 10 seconds. Mood readings that last less than 3 seconds SHALL NOT move the palette, apart from drops. The palette SHALL move by fading, never by jumping.

#### Scenario: Verse to chorus
- **GIVEN** a song whose verse is calm and dark and whose chorus is energetic and bright
- **WHEN** the chorus starts and lasts 20 seconds
- **THEN** within 10 seconds the colors have moved from the blue range into the magenta range, fading through the colors in between

#### Scenario: Short fill ignored
- **GIVEN** a calm song
- **WHEN** a 2-second loud drum fill plays
- **THEN** the palette stays where it was

### Requirement: Builds, drops and breakdowns
The mode SHALL detect a build (energy rising for at least 4 seconds), a drop (a sudden energy and bass rise, usually after a build) and a breakdown (energy falling and staying low for at least 4 seconds). During a build, saturation and brightness SHALL ramp up. On a drop, the light SHALL snap on the next beat to the energetic side of the current palette at the top of the brightness range. During a breakdown, each color SHALL last at least 4 beats with full fades, whatever the tempo band.

#### Scenario: Drop after a build
- **GIVEN** an electronic song building for 8 seconds at 128 BPM
- **WHEN** the drop hits
- **THEN** on the next beat the light snaps to a saturated energetic color at the top of its brightness range

#### Scenario: Breakdown slows the light
- **GIVEN** a 140 BPM song where the light snaps on every beat
- **WHEN** a breakdown keeps the energy low for 8 seconds
- **THEN** colors last at least 4 beats and fade continuously until the energy comes back

#### Scenario: Build ramps up
- **GIVEN** a song at steady energy
- **WHEN** the energy rises steadily for 8 seconds
- **THEN** the light's saturation and brightness rise over those 8 seconds

## MODIFIED Requirements

### Requirement: Mac audio output as the source
The music mode SHALL analyze the audio output of the whole Mac, whatever app plays it and whether it goes to speakers or headphones. It SHALL NOT use the microphone. Audio SHALL be analyzed in memory only and never recorded, written to disk or sent off the Mac. The only data derived from audio that MAY be stored is the feature vectors of moments the user explicitly marks in the tuning window. These SHALL stay on the Mac unless the user exports them.

#### Scenario: Music through headphones
- **GIVEN** the music mode is on and music plays through headphones
- **WHEN** the song plays
- **THEN** the lights react to it

#### Scenario: Room noise ignored
- **GIVEN** the music mode is on and nothing plays on the Mac
- **WHEN** people talk or music plays from another device in the room
- **THEN** the lights do not react to it

#### Scenario: Nothing stored without a mark
- **GIVEN** the music mode is on and the tuning window has never been used
- **WHEN** music plays for an hour
- **THEN** no audio and no audio-derived data has been written to disk

### Requirement: Loudness modulates brightness
While music plays, brightness SHALL follow the music's loudness around the brightness the light had when the mode started. The size of the swing SHALL follow arousal: about ±5 percentage points at the calmest and about ±30 at the most energetic. Brightness SHALL be clamped to 10–100%. The light SHALL never turn off because of quiet music.

#### Scenario: Chorus is brighter
- **GIVEN** the mode started at 60% brightness and the song is energetic (arousal about 0.8)
- **WHEN** the song moves from a quiet verse to a loud chorus
- **THEN** brightness rises toward about 85% and never exceeds 90%

#### Scenario: Calm song stays steady
- **GIVEN** the mode started at 60% brightness and the song is calm (arousal about −0.8)
- **WHEN** the song's loudness varies
- **THEN** brightness stays within about 55–65%

#### Scenario: Quiet passage
- **GIVEN** the mode started at 15% brightness
- **WHEN** the music becomes very quiet
- **THEN** brightness stays at or above 10% and the light stays on

### Requirement: Song changes glide
When the tempo band changes or the palette moves to a different mood anchor, the light SHALL fade from its current color into the new colors over about 3 seconds instead of snapping, then continue with the current timing. A drop is the only exception and snaps.

#### Scenario: Next song is faster
- **GIVEN** a calm, dark 75 BPM song has been playing
- **WHEN** an energetic, bright 140 BPM song starts and its tempo is detected
- **THEN** the light fades from the blue range into the magenta range over about 3 seconds, then snaps on every beat

### Requirement: Before the beat is detected
While music plays but no tempo has been detected yet, the light SHALL drift slowly through the current mood palette, one change about every 4 seconds with full fades. Until a mood has been estimated, it SHALL use the calm, bright palette.

#### Scenario: Song just started
- **GIVEN** the mode is on and a song has just started
- **WHEN** neither tempo nor mood has been estimated yet
- **THEN** the light drifts slowly through amber and gold tones

## REMOVED Requirements

### Requirement: Tempo sets the colors
**Reason**: Tempo alone doesn't capture a song's vibe; songs at the same tempo got the same palette. Replaced by "Mood sets the colors".
**Migration**: Tempo still sets change timing ("Tempo sets change timing") and still contributes to arousal. Colors now come from the mood palette.
