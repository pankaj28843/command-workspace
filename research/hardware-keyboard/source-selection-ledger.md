# Hardware keyboard source selection

Research date: 2026-08-11

## Selected sources

| Source | Why it governs the decision |
| --- | --- |
| [Apple: Handling key presses made on a physical keyboard](https://developer.apple.com/documentation/UIKit/handling-key-presses-made-on-a-physical-keyboard) | Defines physical-key delivery through the active responder chain and the rule that unhandled presses continue to the next responder. |
| [Apple: SwiftUI `KeyPress`](https://developer.apple.com/documentation/swiftui/keypress) | Defines the key, layout-aware characters, modifiers, and down/repeat/up phases exposed by SwiftUI. |
| [Apple: `onKeyPress(_:action:)`](https://developer.apple.com/documentation/swiftui/view/onkeypress(_:action:)) | Confirms that focused views can consume hardware-key presses and that the default overload handles key-down and repeat. |
| Installed iOS SDK SwiftUI interface | Confirms the exact local toolchain surface and its iOS 17 availability before compilation. |

The Apple Developer index used by `docsearch` was created on 2026-05-13 and
reports unknown freshness. The installed SDK interface and compiling tests are
the local signature check; physical-device behavior remains a separate gate.

## Decisions

- Keep key interpretation in the pure `TerminalKeyRouter`; SwiftUI only adapts
  `KeyPress` values and performs the resulting action.
- Return `.ignored` for ordinary text and Command shortcuts so native text
  editing, keyboard layouts, selection, copy, and paste retain control.
- Consume arrows, editing keys, Tab, Escape, and Unix Control combinations only
  when CommandWorkspace owns their terminal meaning.
- Preserve Option-modified text by default. Option-as-Meta needs an explicit
  terminal preference once a raw terminal surface exists; forcing it now
  breaks international layout characters.
- Buffer input while an interactive provider starts. A running native or
  embedded-Python one-shot command must not advertise a stdin surface it cannot
  service.
- Normal cursor sequences are sufficient for the current shell/readline proof.
  Application-cursor mode, bracketed paste, and full-screen editor behavior
  belong to the terminal-emulation state machine, not this key adapter.

## Rejected shortcuts

- `UIKeyCommand` alone: appropriate for app shortcuts, but too narrow for a
  terminal stream that needs text, modifiers, repeat events, and responder
  pass-through.
- Sending every physical character directly from `onKeyPress`: duplicates the
  focused text field and breaks composed/layout-aware input.
- Calling simulator key injection physical-device evidence: it proves the app
  path, not Apple keyboard hardware or Bluetooth behavior.
