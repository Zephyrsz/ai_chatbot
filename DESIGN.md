---
name: Operate for iOS
description: A native call console for full-duplex AI voice.
colors:
  mint: "rgb(31% 88% 75%)"
  blue: "rgb(43% 66% 100%)"
  ink: "rgb(3.6% 5.2% 7.7%)"
  panel: "rgb(6% 8.6% 12.5%)"
  muted: "rgb(65% 71% 77%)"
  hang-up: "rgb(100% 57% 64%)"
typography:
  call-status:
    fontFamily: "system-ui"
    fontWeight: 600
  section-title:
    fontFamily: "system-ui"
    fontWeight: 600
  call-action:
    fontFamily: "system-ui"
    fontWeight: 600
  transcript-body:
    fontFamily: "system-ui"
  channel-title:
    fontFamily: "system-ui"
    fontWeight: 600
  role-label:
    fontFamily: "system-ui"
    fontWeight: 600
  log-caption:
    fontFamily: "ui-monospace"
rounded:
  voice-stage: "16px"
  transcript-turn: "14px"
  capsule: "9999px"
spacing:
  content-gutter: "20px"
  section-gap: "24px"
  channel-gap: "12px"
  transcript-gap: "14px"
  control-gap: "8px"
components:
  voice-stage:
    backgroundColor: "{colors.panel}"
    rounded: "{rounded.voice-stage}"
    padding: "{spacing.content-gutter}"
  transcript-turn:
    backgroundColor: "{colors.panel}"
    typography: "{typography.transcript-body}"
    rounded: "{rounded.transcript-turn}"
    padding: "14px"
  start-call:
    backgroundColor: "{colors.mint}"
    textColor: "{colors.ink}"
    typography: "{typography.call-action}"
    rounded: "{rounded.capsule}"
    height: "54px"
  end-call:
    backgroundColor: "{colors.hang-up}"
    textColor: "{colors.ink}"
    typography: "{typography.call-action}"
    rounded: "{rounded.capsule}"
    height: "54px"
  waveform:
    width: "94px"
    height: "34px"
---

# Design System — Operate for iOS

## Overview

**Creative North Star: "The Midnight Voice Console"**

Operate’s iOS app carries the web console’s midnight palette and paired voice channels into a native call screen. The call state and both channels stay easy to scan while the conversation scrolls. SwiftUI navigation, forms, and sheets carry secondary tasks.

**Key Characteristics:**

- Midnight canvas with tonal panels.
- Mint for the caller and blue for the assistant.
- Text status paired with a compact waveform.
- A persistent call action in the bottom safe area.

The tokens reflect `Chatbot/ChatbotApp.swift`. CSS pixel values represent SwiftUI points for portable previews. The capsule token represents the platform shape. The call-action height is a minimum for the label.

## Colors

### Primary

- **Mint** identifies the microphone channel, user transcript labels, the live indicator, and the idle call action. It is also the global SwiftUI tint.

### Secondary

- **Blue** identifies the assistant channel and assistant transcript labels.
- **Pink** identifies the cancel and end-call action through the custom hang-up tint. Inline errors use the platform’s semantic pink alongside a symbol and explanatory text.

### Neutral

- **Ink** covers the call canvas, including safe areas, and colors the capsule’s label and icon.
- **Panel** lifts the voice stage and transcript turns from the canvas through a lighter tone.
- **Muted** supports channel details, session notes, the transcript empty state, and the idle status indicator. Settings use system foreground styles.

## Typography

Use the iOS system family and SwiftUI semantic text styles. Set call state in semibold `.title2`, conversation headings in semibold `.title3`, and the primary call action in `.headline`. Use semibold `.subheadline` for channel names and `.caption` for their supporting status. Transcript text uses `.body` and role labels use semibold `.caption`. Developer logs use monospaced `.caption`.

## Layout

Center the scroll content and call controls in matching containers capped at 610 pt with 20 pt horizontal padding. Space major sections 24 pt apart. Stack provider selection, voice status, conditional call feedback, and transcript in reading order. Pin the call controls using a bottom safe-area inset. Gear, history, and replay controls provide at least 44 pt touch targets.

## Elevation & Depth

Tonal layering gives the call screen its depth. The voice stage and turns use the panel fill, the voice stage uses a native divider, and the controls use SwiftUI’s bar material. Native sheets supply elevation for settings and reply replacement.

## Shapes

Use the 16 pt stage corner and 14 pt transcript corner. Use the system capsule for the main action and small capsules for waveform bars. Navigation and forms retain native control shapes.

## Components

### Call controls

The prominent capsule fills the available width. Start call uses mint and a handset symbol. Cancel connection and End call use the hang-up tint and handset-down symbol. The closing state disables the action. For a live Doubao call, Replace reply sits above the capsule as a secondary action.

### Voice stage

Show the current phase as text. Use a dot at rest or during a live call and a small spinner during connection or teardown. Each channel pairs an SF Symbol, name, status, and eleven-bar waveform. Mint follows microphone level. Blue shows playback activity. Pause waveform animation when the channel goes idle or Reduce Motion is enabled.

### Transcript turns

Each turn uses a panel with 14 pt inner padding, a channel-colored role label, and selectable text. Show the Live marker when a turn is pending. Offer replay and stop through distinct SF Symbols when audio is available and the call is idle.

### Navigation and settings

Use a native navigation stack, a segmented provider picker, and a gear on the trailing edge. Present settings and reply replacement as sheets with inline titles and system toolbar actions. Use native forms for settings, a list for developer logs, and a confirmation dialog for clearing conversation history.

## Do's and Don'ts

- **Do** pair channel colors and waveform activity with text status.
- **Do** keep the primary call action available while the transcript scrolls.
- **Do** honor Reduce Motion for the waveforms and live transcript scrolling.
