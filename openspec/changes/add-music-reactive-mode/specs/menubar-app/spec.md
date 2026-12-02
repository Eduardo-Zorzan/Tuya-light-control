# Spec Delta

## MODIFIED Requirements

### Requirement: Menu bar only presence
The app SHALL run as a menu bar utility with a cat-bulb icon in the macOS menu bar, with no separate status dot, and SHALL NOT show a Dock icon or appear in the app switcher.

#### Scenario: Launch
- **WHEN** the app starts
- **THEN** the cat-bulb icon appears in the menu bar and no Dock icon appears

## ADDED Requirements

### Requirement: Menu bar icon shows the light color
The cat in the menu bar icon SHALL be drawn in the active light's current color: the hue and saturation at full brightness in color mode, or the matching white tone in white mode. When "All lights" is selected, it SHALL use the first light's color. When the light is off or not connected, the cat SHALL be drawn in the menu bar's normal text color at reduced opacity. The icon SHALL update whenever the light's color, power or connection changes.

#### Scenario: Color light
- **GIVEN** the active light is on in magenta at 30% brightness
- **WHEN** the user looks at the menu bar
- **THEN** the cat is drawn in full-brightness magenta and no dot is shown next to it

#### Scenario: White light
- **GIVEN** the active light is on in white at 2700K
- **WHEN** the user looks at the menu bar
- **THEN** the cat is drawn in a warm white tone

#### Scenario: Light off
- **GIVEN** the active light is off
- **WHEN** the user looks at the menu bar
- **THEN** the cat is drawn in the menu bar's text color at reduced opacity, in both light and dark menu bars

#### Scenario: Color change updates the icon
- **GIVEN** the cat is drawn in blue
- **WHEN** the user picks green on the color wheel
- **THEN** the cat turns green
