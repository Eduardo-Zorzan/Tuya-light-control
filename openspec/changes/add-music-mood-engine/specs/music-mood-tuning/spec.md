# Spec Delta

## Purpose

Lets the user teach music mode their own sense of a song's mood: they label moments of music, train a personal mood model from those labels, and choose whether the light follows that model or the built-in mood.

## ADDED Requirements

### Requirement: Tuning window
While the music mode is on, the Modo Música card SHALL offer an "Ajustar" action that opens a tuning window. The window SHALL show a mood pad (arousal on one axis, valence on the other) with the color each point would produce, and the current estimated mood as a moving marker.

#### Scenario: Open the tuning window
- **GIVEN** the music mode is on
- **WHEN** the user chooses "Ajustar" on the Modo Música card
- **THEN** the tuning window opens and the current mood marker moves as the music plays

#### Scenario: Pad previews colors
- **GIVEN** the tuning window is open
- **WHEN** the user hovers over the energetic, dark corner of the pad
- **THEN** the pad shows red/crimson there

### Requirement: Mark a moment
In the tuning window, the user SHALL be able to mark the music currently playing with a point on the mood pad. Each mark SHALL store the feature vectors of the last few seconds of audio with the chosen arousal and valence. It SHALL NOT store audio. Marking SHALL NOT change what the light is doing.

#### Scenario: Mark a calm moment
- **GIVEN** the tuning window is open and music is playing
- **WHEN** the user clicks the calm, dark area of the pad
- **THEN** one example is stored with that arousal and valence, and the example count goes up by one

#### Scenario: Nothing playing
- **GIVEN** the tuning window is open and the mode is waiting for music
- **WHEN** the user clicks the pad
- **THEN** no example is stored and the window says that music must be playing

### Requirement: Manage examples
The tuning window SHALL show how many examples are stored. It SHALL let the user undo the last mark, delete all examples, and export all examples to a file the user chooses. Examples SHALL persist across app launches and stay on the Mac unless exported.

#### Scenario: Undo a wrong mark
- **GIVEN** 12 examples are stored
- **WHEN** the user chooses "Desfazer"
- **THEN** 11 examples remain and the most recent one is gone

#### Scenario: Export
- **GIVEN** examples are stored
- **WHEN** the user exports them and picks a location
- **THEN** a file with every example's feature vectors and labels is written there, and nothing else is written outside the app

#### Scenario: Delete all
- **GIVEN** examples are stored
- **WHEN** the user deletes all examples and confirms
- **THEN** no examples remain, including after relaunch

### Requirement: Import a personal model
The tuning window SHALL let the user import a mood model file trained from exported examples. The app SHALL check that the model takes the inputs and gives the outputs it expects. It SHALL reject an incompatible file with a message and keep the current mood source. A valid model SHALL replace any previously imported one.

#### Scenario: Valid model
- **GIVEN** the user trained a model with the repo's training tool
- **WHEN** they import it
- **THEN** the window shows it as "Meu modelo" with its import date

#### Scenario: Wrong file
- **GIVEN** the user picks a file that is not a compatible mood model
- **WHEN** they import it
- **THEN** the window shows that the file is not compatible and the mood source does not change

### Requirement: Choose the mood source
The user SHALL be able to switch the mood source between the built-in mood and their imported model at any time, including while music plays. The switch SHALL take effect within 2 seconds without interrupting the mode. The choice SHALL persist across launches. If the selected model is missing or fails to load, the mode SHALL fall back to the built-in mood and the window SHALL say so.

#### Scenario: Switch while playing
- **GIVEN** the mode is on with the built-in mood and an imported model is available
- **WHEN** the user selects "Meu modelo"
- **THEN** within 2 seconds the mood marker and the light follow the imported model, and the light keeps reacting without a pause

#### Scenario: Model removed
- **GIVEN** "Meu modelo" was selected and the model file can no longer be loaded
- **WHEN** the mode starts
- **THEN** the mode uses the built-in mood and the tuning window shows that the personal model is unavailable

### Requirement: Compare mood sources
The tuning window SHALL show, for each available mood source, how far its estimate is on average from the user's stored labels, so the user can see which one matches their taste.

#### Scenario: Compare after training
- **GIVEN** 200 examples are stored and a personal model is imported
- **WHEN** the user opens the tuning window
- **THEN** it shows the average error of the built-in mood and of "Meu modelo" against those examples
