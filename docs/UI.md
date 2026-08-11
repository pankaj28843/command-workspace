# UI direction and visual evidence

CommandWorkspace uses one terminal-first surface with two adaptive shells:

- iPhone: a direct terminal surface for the selected local session. Home and
  Tools are not competing tabs on the small screen; the terminal owns the
  entire first interaction.
- iPad: Home and the shared session list occupy the navigation sidebar,
  Terminal is the dominant detail pane and preferred compact destination, and
  Tools is an adaptive inspector when width allows. Tools must not force
  Terminal into a narrow third column.

The visual language is deliberately sparse: a monospaced transcript, a small
prompt composer, quiet runtime context, and no cards around individual runs.
The first acceptance fixture is `uvx yt-dlp --help`; it is executed by the
bundled guest, not simulated by the UI. The UI and runtime contract remains
generic: another package with a compatible wheel uses the same command path
and cache semantics.

## Terminal contract

The transcript is an append-only textual record:

```text
$ command exactly as submitted
program output in observed order
exit 0 · duration
```

The empty canvas contains no product name, onboarding paragraph, sample output,
or fake ready row. It shows only a compact one-line runtime/path context row
and a ready prompt. The centered navigation-title menu identifies the selected
session without repeating it in a larger header. There is no separate Run
button or sample-command CTA. The command echo is ordinary terminal text; the
`~ %` is the prompt cue.

The runtime boundary owns one ordered event stream. Chunks preserve exact text
and channel provenance without being treated as lines. The UI must not invent
newlines, reorder stdout and stderr, or claim exact process write ordering when
it only knows concurrent pipe read order. Lifecycle metadata is factual: a
cancel request is not “cancelled” until the provider reports termination.

Live-edge following is view state, not a consequence of run count. While the
user is at the bottom, batched new output keeps the bottom visible. After the
user scrolls upward, output does not move the viewport; one small “Jump to
latest” affordance is sufficient. Selection and VoiceOver focus must not be
stolen by new output.

The composer is native single-line editing until a full-screen PTY surface
exists. At a shell prompt, Return frames one ordinary command for the
persistent shell. While a foreground command owns the PTY, the same field is
labelled `stdin >`; Return sends its line as terminal input, while Tab, Escape,
and Up/Down send their terminal control bytes. The accessory also exposes
explicit Select all, Copy output, and Paste actions so a long help page or a
download command does not depend on discovering a long-press gesture. The
field remains a small native line bridge: it does not echo every keystroke
into the transcript or pretend to render cursor movement. Paste uses the
system clipboard, the stop control sends an interrupt, and the keyboard
button dismisses editing. A cancellation path is
`running → stopping → provider-reported result`.

The focused field also receives SwiftUI hardware-key events on iOS 17 and
later. At the prompt, physical Up/Down use the same history core as the
accessory. During an interactive guest command, arrows, navigation keys, Tab,
Escape, Return, and Unix Control combinations route to terminal bytes; startup
input is buffered until the provider stream exists. Ordinary characters,
Command shortcuts, and Option-modified layout text remain native text input.
The simulator proves physical-key-style Up routing; Return is covered by the
line-submission core because XCTest does not reliably distinguish physical
Return from the software keyboard on iOS. Apple keyboard accessories and
Bluetooth keyboards still require the paired-device smoke; application-cursor
mode and full-screen editors remain a later terminal-emulation slice.

The session context also contains a compact shell menu. It offers only the
bundled POSIX `sh`, Bash, and Zsh executables; the selected name is recorded in
the session journal and spoken in the combined context label. The menu is
available before the persistent shell session starts and becomes disabled once
the first command has opened that session, so changing shells cannot strand an
existing process. The disclosure chevron is intentional: the shell name is
both runtime context and an actionable pre-session choice.

## Session navigation

The iPhone navigation bar keeps session creation and switching primary: the
center title is a menu containing every session and its textual `running` or
`ready` state, while a persistent `+` creates and selects a new session. The
menu supports rename and close; a running session cannot be closed, and the
last session is retained. Command-T creates a session and Command-1 through
Command-9 select the corresponding session for a physical keyboard workflow.

The iPad sidebar presents the same registry rather than a second session
model. Each session owns its draft, command history, transcript, cwd, shell
task, runtime adapters, continuation lease, and journal. Switching never
interrupts a running command. Titles, order, selected session, and individual
journals survive relaunch, and the old single-session journal is copied into
the first catalog entry without deleting the source during migration.

## Home, Files, and Tools

Home is a thin browser over the same `Documents/Home` directory used by the
guest at `/home/workspace`; it is not a second document store. Files is the
boundary for external locations: import/export is explicit, destination writes
are staged and moved without overwrite, and an external security-scoped
capability is not persisted as an unexplained shell path. The current Home
slice lists entries, shows the canonical location, imports through
`fileImporter`, and exports files through the system document picker. Interactive
physical Files verification is still pending.

Tools reports detected capability and provenance rather than offering GUI
commands. It may show unavailable or experimental entries for `apk`, Python,
`uvx`, ffmpeg, ffprobe, and aria2c, but a catalog row is not execution proof.
Payload details, active/previous versions, update progress, and recovery state
must stay subordinate to the command/runtime truth.

## Design inputs

The concept pass used the ChatGPT Pro product/UI discussion, then compared the
implementation against the iSH, a-Shell, and Termius references. The useful
cutline was “open a folder, run Unix locally, keep the result.” The resulting
adjustments are:

- make the Local shell, current directory, runtime, and ready/running state
  visible without dashboard chrome;
- make the terminal prompt the primary action and remove the standalone Run
  button, sample CTA, and small-screen tab bar;
- preserve the iPad split view while moving Tools to an adaptive inspector;
- use native editing and one provider-backed path per persistent session;
- keep Dynamic Type, contrast, selection, VoiceOver, and touch targets on the
  accessibility checklist.

The generated visual reference board is local design input, not a runtime
dependency. The actual simulator captures and the focused visual-reasoning
report are generated under `.artifacts/` by `make simulator-screenshot` and
`make visual-reasoning`; those outputs are ignored so the repository stays
small and reproducible.

The built-in image generation lane produced the earlier reference board. The
separate ChatGPT image-tool request could not be completed because provider
selection/authentication failed before a request was sent; no image result
from that lane is represented as evidence.

The first app icon follows the same evidence path. The original generated
source is kept at `.artifacts/design/commandworkspace-icon-original.png` for
local review, its whole image and focused tiles were checked with
`ui-visual-reasoning`, and the app consumes a resized 1024-pixel copy at
`CommandWorkspace/Resources/Assets.xcassets/AppIcon.appiconset/`. It is a
replaceable visual asset, not a runtime dependency or proof of product
behavior.

## Validation

```sh
make test
make simulator-screenshot
make visual-reasoning \
  SCREENSHOT=.artifacts/screenshots/commandworkspace-iphone.png \
  GOAL='reduce wasted chrome while keeping terminal entry, runtime state, and iPad workspace hierarchy obvious'
```

The 2026-08-11 visual review accepted the intentional blank canvas and found no
clipping after the terminal-first pivot. A follow-up pass removed the repeated
session strip in favor of the centered title switcher plus persistent `+`, and
compressed the runtime/path header into one status row. Focused UI tests create
and switch independent sessions and leave a command running in the background
session. Large retained
transcripts use a bounded visible window so the terminal remains responsive
after relaunch; the complete journal is still persisted. The current
implementation uses one ordered transcript model, a persistent shell
boundary, a real Home list/import/export boundary, and a dark terminal surface
with compact runtime context. Full ANSI rendering, user-controlled live-edge
scroll behavior, and physical-device Files/background evidence remain open.
Reports are generated under `.artifacts/ui-visual-reasoning/`; the durable
review decisions are in the planning capsule's ChatGPT iteration records.
