# Keyboard and bounded background review packet

Date: 2026-08-11

## Decision in scope

Choose the smallest useful interaction slice for an iOS/iPadOS local terminal:

- a native command composer that remains truthful about its current one-line
  shell boundary;
- a compact accessory row for shell controls that can be implemented as real
  editing actions or provider-backed input;
- a visible, quiet state for a command that is running, has received an
  interrupt request, or was interrupted while the app was relaunched;
- a layout that works on iPhone, iPad split view, Dynamic Type, touch, and a
  hardware keyboard.

The product is private-use, source-public-ready, and terminal-first. It is not
trying to imitate a full-screen terminal emulator before the runtime supports
one.

## Current evidence

- The app uses one persistent Alpine guest shell and a native single-line
  `TextField` composer.
- The bundled guest currently contains `/bin/sh`, `/bin/bash`, and `/bin/zsh`.
- `set -f` works in the guest and is covered by a simulator UI test.
- Return submits the command; the stop button requests provider interruption.
- The store persists runs and turns unfinished runs into `interrupted` on a
  fresh launch.
- Background execution requests only iOS's bounded `beginBackgroundTask`
  grace period. Expiration requests interruption and persists the journal; it
  does not promise indefinite execution.
- Existing UI is a dark terminal surface with a compact path/runtime row,
  append-only run transcript, and a bottom prompt. The current iPhone capture
  is attached as `commandworkspace-iphone.png`.
- There is no shell picker, command-history model, accessory keyboard, or
  explicit “background grace / recovered” state yet.

## Concrete review questions

1. On iPhone, which five or fewer accessory actions provide the most value for
   shell work without becoming a decorative toolbar? Consider Tab, Escape,
   Up/Down history, Ctrl-C, arrows, paste, and keyboard dismissal. Separate
   actions that can be implemented immediately from actions that require a
   real PTY byte path.
2. On iPad, how should that accessory row behave with a hardware keyboard and
   split-view/inspector layout? Give one responsive arrangement, not a menu of
   alternatives.
3. What visual language communicates “running”, “interrupt requested”,
   “bounded background grace”, and “recovered as interrupted” without adding a
   dashboard or falsely implying background execution is guaranteed?
4. Propose a minimal screen-state contract and a focused acceptance test for
   this slice. Call out any control or label that would be misleading under the
   current runtime.

## Constraints

- Preserve the sparse terminal surface and prompt as the primary action.
- Prefer a deep, testable command/history/input model and a thin SwiftUI view.
- Do not add a fake PTY keyboard, package browser, or indefinite background
  promise.
- Keep the implementation small enough to verify on simulator and then
  reinstall on the paired iPhone and iPad.

Please answer as a critical product and interaction review grounded in this
packet and the attached current screenshot. Rank recommendations by value and
implementation truth, then give one concrete first slice.
