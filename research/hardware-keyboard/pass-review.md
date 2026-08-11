# Hardware keyboard research review

Status: sufficient for the first focused-input implementation; incomplete for
full-screen terminal claims.

- Primary authority: Apple Developer documentation plus the installed iOS SDK.
- Query families covered: physical press delivery, responder-chain ownership,
  SwiftUI key events, modifier/character data, repeat phases, and key-command
  alternatives.
- Implementation evidence: pure routing tests cover arrows, navigation keys,
  modifiers, Control bytes, composer history, and startup interruption. A
  simulator UI test drives a physical-keyboard-style Up event through the
  focused field into the guest; Return still uses the software-keyboard event
  in automation because iOS XCTest did not deliver `typeKey(.return)` reliably.
- Remaining counterexamples: application cursor mode requested by Vim, Option
  as Meta, bracketed paste, terminal resize, and raw full-screen rendering.
- Required next evidence: run the keyboard smoke on the paired iPad keyboard
  and a Bluetooth keyboard, including Danish-layout symbols, held-key repeat,
  Control-C, Up/Down, Return, and reconnect after app backgrounding.

No source supports claiming indefinite background execution or complete PTY
semantics from this adapter.
