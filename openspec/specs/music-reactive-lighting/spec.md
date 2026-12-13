# music-reactive-lighting Specification

## Purpose

Makes the selected lights follow the music playing on the Mac, adapting how often colors change, how they transition, which colors are used and how bright they are to the song's tempo and loudness.

## Requirements

### Requirement: Music mode card
The Cenas tab SHALL show a "Modo Música" card next to the built-in scenes. Tapping it while the mode is off SHALL start the music mode for the selected light(s); tapping it while the mode is on SHALL stop it. The card SHALL be highlighted while the mode is on.

#### Scenario: Start the mode
- **GIVEN** the music mode is off and a light is selected
- **WHEN** the user taps "Modo Música"
- **THEN** the music mode starts for that light, the light turns on if it was off, and the card is highlighted

#### Scenario: Stop the mode from the card
- **GIVEN** the music mode is on
- **WHEN** the user taps "Modo Música"
- **THEN** the mode stops, the light keeps its current color, and the card is no longer highlighted

### Requirement: Music mode status
While the mode is on, the card SHALL show its current status: detecting the beat, the detected tempo in BPM, waiting for music, or audio permission needed.

#### Scenario: Tempo shown
- **GIVEN** the music mode is on and a 120 BPM song is playing
- **WHEN** the tempo has been detected
- **THEN** the card shows about 120 BPM

#### Scenario: Waiting for music
- **GIVEN** the music mode is on
- **WHEN** no audio is playing
- **THEN** the card shows that it is waiting for music

### Requirement: Mac audio output as the source
The music mode SHALL analyze the audio output of the whole Mac, whatever app plays it and whether it goes to speakers or headphones. It SHALL NOT use the microphone. Audio SHALL be analyzed in memory only and never recorded, written to disk or sent off the Mac.

#### Scenario: Music through headphones
- **GIVEN** the music mode is on and music plays through headphones
- **WHEN** the song plays
- **THEN** the lights react to it

#### Scenario: Room noise ignored
- **GIVEN** the music mode is on and nothing plays on the Mac
- **WHEN** people talk or music plays from another device in the room
- **THEN** the lights do not react to it

### Requirement: Audio capture permission
The first time the music mode starts, the app SHALL request the macOS permission to capture audio from other apps. If the permission is denied, the mode SHALL not drive the lights, and the card SHALL show that the permission is needed with a way to open the matching System Settings pane.

#### Scenario: Permission denied
- **GIVEN** the user denied audio capture permission
- **WHEN** the user taps "Modo Música"
- **THEN** the light does not change and the card shows that audio permission is needed with a button to open System Settings

#### Scenario: Permission granted later
- **GIVEN** the card shows that audio permission is needed
- **WHEN** the user grants the permission and taps "Modo Música" again
- **THEN** the music mode starts normally

### Requirement: Tempo detection
The mode SHALL estimate the tempo and beat positions of the playing audio, report tempo only within 70–160 BPM by folding double or half readings into that range, and follow tempo changes within a song.

#### Scenario: Double-time reading folded
- **GIVEN** a song whose beat analysis also fits 180 BPM
- **WHEN** the tempo is detected
- **THEN** the mode uses 90 BPM

#### Scenario: Detection time
- **GIVEN** the music mode is on and a song with a steady beat starts
- **WHEN** at most 8 seconds of the song have played
- **THEN** a tempo has been detected

### Requirement: Tempo sets change timing
Color changes SHALL be aligned to detected beats. The tempo SHALL set how many beats each color lasts and what fraction of that interval is a fade, using these bands:

| Tempo | Color lasts | Fade portion |
|---|---|---|
| below 80 BPM | 4 beats | 100% |
| 80–110 BPM | 2 beats | 70% |
| 110–135 BPM | 1 beat | 30% |
| above 135 BPM | 1 beat | instant |

#### Scenario: Slow song
- **GIVEN** a 70 BPM song
- **WHEN** the mode drives the light
- **THEN** the color changes about every 3.4 s and fades continuously between colors

#### Scenario: Fast song
- **GIVEN** a 150 BPM song
- **WHEN** the mode drives the light
- **THEN** the color snaps to a new color on every beat

### Requirement: Stable timing band
The mode SHALL switch to a different timing band only after the detected tempo has stayed in the new band for at least 4 seconds.

#### Scenario: Drum fill does not change the style
- **GIVEN** a song at 108 BPM
- **WHEN** a 2-second passage is read as 115 BPM
- **THEN** the light keeps changing every 2 beats with 70% fades

#### Scenario: Real tempo change
- **GIVEN** a song at 108 BPM
- **WHEN** the tempo rises to 120 BPM and stays there for 4 seconds
- **THEN** the light starts changing every beat with short fades

### Requirement: Tempo sets the colors
Each new color SHALL be picked from the hue range and saturation range of the current tempo band, and two consecutive colors SHALL differ in hue. Hue steps SHALL be small in slow bands and large in fast bands.

| Tempo | Hues | Saturation |
|---|---|---|
| below 80 BPM | 15°–45° (amber, peach) | 55–70% |
| 80–110 BPM | 330°–15° (coral, rose) | 70–85% |
| 110–135 BPM | 220°–300° (blue, violet, magenta) | 85–95% |
| above 135 BPM | 120°–200° (green, cyan) | 95–100% |

#### Scenario: Slow song stays warm
- **GIVEN** a 70 BPM song
- **WHEN** the mode picks colors for one minute
- **THEN** every color has a hue between 15° and 45° and saturation between 55% and 70%

#### Scenario: Fast song is vivid
- **GIVEN** a 145 BPM song
- **WHEN** the mode picks colors for one minute
- **THEN** every color has a hue between 120° and 200° and saturation of at least 95%

### Requirement: Song changes glide
When the tempo band changes, the light SHALL fade from its current color into the new band's colors over about 3 seconds instead of snapping, then continue with the new band's timing.

#### Scenario: Next song is faster
- **GIVEN** a 75 BPM song has been playing
- **WHEN** a 140 BPM song starts and its tempo is detected
- **THEN** the light fades from amber into the green-to-cyan range over about 3 seconds, then snaps on every beat

### Requirement: Loudness modulates brightness
While music plays, brightness SHALL follow the music's loudness within ±15 percentage points of the brightness the light had when the mode started, clamped to 10–100%. The light SHALL never turn off because of quiet music.

#### Scenario: Chorus is brighter
- **GIVEN** the mode started at 60% brightness
- **WHEN** a song moves from a quiet verse to a loud chorus
- **THEN** brightness rises toward 75% and never exceeds it

#### Scenario: Quiet passage
- **GIVEN** the mode started at 15% brightness
- **WHEN** the music becomes very quiet
- **THEN** brightness stays at or above 10% and the light stays on

### Requirement: Before the beat is detected
While music plays but no tempo has been detected yet, the light SHALL drift slowly through the slowest band's colors.

#### Scenario: Song just started
- **GIVEN** the mode is on and a song has just started
- **WHEN** the tempo is not yet detected
- **THEN** the light drifts slowly through amber tones

### Requirement: Silence and pause
When no audio has played for 2 seconds, the light SHALL hold its current color dimmed by 20% of its brightness while the mode stays on. When audio resumes, the mode SHALL pick up again without the user doing anything.

#### Scenario: Pause and resume
- **GIVEN** the mode is on and a song is playing
- **WHEN** the user pauses playback for a minute and then resumes it
- **THEN** the light holds a dimmed color during the pause and reacts to the music again after resuming

### Requirement: Other changes end the mode
Any other change the user makes to a light the mode is driving (power, color, white temperature, brightness, a scene or a favorite) SHALL stop the music mode, and that change SHALL be applied.

#### Scenario: User picks a scene
- **GIVEN** the music mode is on
- **WHEN** the user selects "Pôr do Sol"
- **THEN** the music mode stops and the light shows the Pôr do Sol scene

#### Scenario: User turns the light off
- **GIVEN** the music mode is on
- **WHEN** the user turns the light off
- **THEN** the music mode stops and the light stays off

### Requirement: Multiple lights in sync
When the mode drives several lights, all of them SHALL receive the same color at the same beat.

#### Scenario: All lights selected
- **GIVEN** two lights are selected and the mode is on
- **WHEN** the color changes on a beat
- **THEN** both lights change to the same color at the same time

### Requirement: Menu bar icon follows the music
While the music mode is on, the cat in the menu bar icon SHALL change color together with the light: every fade step and every snap sent to the light SHALL be shown on the icon at the same time, including the glide between songs. The icon SHALL keep following the music while the popover is closed.

#### Scenario: Snaps on the icon
- **GIVEN** the music mode is on with a 150 BPM song and the popover is closed
- **WHEN** the light snaps to a new color on a beat
- **THEN** the cat in the menu bar changes to the same color at the same moment

#### Scenario: Fades on the icon
- **GIVEN** the music mode is on with a 70 BPM song
- **WHEN** the light fades from amber to peach
- **THEN** the cat in the menu bar fades through the same colors

### Requirement: Light goes offline
If a light the mode drives goes offline, the mode SHALL keep running for the other lights. When that light reconnects, it SHALL show the mode's current color, not a backlog of the changes it missed.

#### Scenario: Reconnect mid-song
- **GIVEN** two lights are driven and one goes offline for 30 seconds
- **WHEN** it reconnects
- **THEN** it shows the same current color as the other light within one color change

### Requirement: Mode runs in the background
The music mode SHALL keep running when the popover closes, and it SHALL stop when the app quits. It SHALL NOT restart on its own when the app next launches.

#### Scenario: Popover closed
- **GIVEN** the music mode is on
- **WHEN** the user closes the popover
- **THEN** the lights keep following the music

#### Scenario: App relaunched
- **GIVEN** the music mode was on when the app quit
- **WHEN** the app launches again
- **THEN** the music mode is off
