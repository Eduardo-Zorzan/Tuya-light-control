# menubar-app Specification

## Purpose

Defines how the app lives in the macOS menu bar: its icon, the popover window it opens, keyboard access, startup behavior and how it quits.

## Requirements

### Requirement: Menu bar only presence
The app SHALL run as a menu bar utility with a cat-bulb icon in the macOS menu bar, with no separate status dot, and SHALL NOT show a Dock icon or appear in the app switcher.

#### Scenario: Launch
- **WHEN** the app starts
- **THEN** the cat-bulb icon appears in the menu bar and no Dock icon appears

### Requirement: Popover toggle
Clicking the menu bar icon SHALL open the control popover anchored below the icon, and clicking it again SHALL close it. The popover SHALL open in under 300 ms showing the last known state immediately, without waiting for the light.

#### Scenario: Open popover
- **WHEN** the user clicks the menu bar icon
- **THEN** the popover appears below the icon with the Luz tab and the last known light state

### Requirement: Popover dismissal
The popover SHALL close when the user clicks outside it, switches to another app, or presses Escape.

#### Scenario: Click outside
- **GIVEN** the popover is open
- **WHEN** the user clicks on the desktop
- **THEN** the popover closes

### Requirement: Popover layout and style
The popover SHALL follow the reference mockup: a dark translucent window with rounded corners and an arrow pointing to the icon, a header with the active light name and connection dot, the power switch, the cat-bulb emblem and the title, and a segmented control with the tabs "Luz", "Cenas" and "Ajustes". The UI language SHALL be Brazilian Portuguese.

#### Scenario: Switch tab
- **WHEN** the user clicks "Cenas"
- **THEN** the Cenas tab is highlighted and its content replaces the Luz content

### Requirement: Settings tab
The Ajustes tab SHALL contain the active light selector (including "All lights"), the list of registered lights with their connection status and a way to add, edit or remove lights, the "Iniciar com o macOS" toggle, the app version, the shortcut hint, and a "Sair" (Quit) action.

#### Scenario: Light status in settings
- **GIVEN** one light connected and one offline
- **WHEN** the user opens Ajustes
- **THEN** each light is listed with its own status

### Requirement: Global shortcut
Pressing ⌘⇧L anywhere in macOS SHALL toggle the popover.

#### Scenario: Shortcut from another app
- **GIVEN** another app is focused and the popover is closed
- **WHEN** the user presses ⌘⇧L
- **THEN** the popover opens

### Requirement: Launch at login
The "Iniciar com o macOS" setting SHALL register or unregister the app as a login item, and SHALL default to on after first setup.

#### Scenario: Disable launch at login
- **WHEN** the user turns "Iniciar com o macOS" off
- **THEN** the app is removed from the macOS login items and does not start at next login

### Requirement: Quit
The app SHALL provide a Quit action in the Ajustes tab and in the menu bar icon's right-click menu. Quitting SHALL close all light connections without changing the lights' state.

#### Scenario: Quit leaves lights as they are
- **GIVEN** the light is on in blue
- **WHEN** the user quits the app
- **THEN** the app exits and the light stays on in blue

### Requirement: Local network permission
The app SHALL declare its use of the local network so macOS prompts for Local Network access, and SHALL show a clear message with a link to System Settings when access is denied.

#### Scenario: Permission denied
- **GIVEN** the user denied Local Network access
- **WHEN** the app tries to connect to a light
- **THEN** the popover explains that Local Network access is required and how to enable it

### Requirement: Segmented controls respond across their full area
Each segment of the popover's segmented controls (the Luz / Cenas / Ajustes tab bar and the Cor RGB / Branco CCT mode toggle on the Luz tab) SHALL respond to a click anywhere inside its visible bounds, including padding around the icon and label. This SHALL hold whether the segment is active or inactive.

#### Scenario: Click empty space of an inactive tab
- **GIVEN** the popover is open on the Luz tab
- **WHEN** the user clicks inside the Cenas tab segment, away from its icon and "Cenas" label
- **THEN** the Cenas tab becomes active and its content replaces the Luz content

#### Scenario: Click the edge of a tab segment
- **GIVEN** the popover is open on the Cenas tab
- **WHEN** the user clicks near the left or right edge of the Ajustes segment, still within its pill area
- **THEN** the Ajustes tab becomes active

#### Scenario: Click empty space of the inactive mode option
- **GIVEN** the Luz tab shows the light in Cor RGB mode
- **WHEN** the user clicks inside the Branco CCT option's pill, outside its text
- **THEN** the light switches to white mode and Branco CCT is shown as selected

#### Scenario: Clicks outside the segments do nothing
- **WHEN** the user clicks in the gap between two tab segments or outside the tab bar
- **THEN** the selected tab does not change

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
