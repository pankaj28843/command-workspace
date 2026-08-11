# CommandWorkspace

CommandWorkspace is a source-public-ready iPhone/iPad terminal workspace for
one owner. Its shape is Unix-like, but its runtime is designed around iOS: a
persistent home directory, Files integration, signed native tools, Python
tooling where the embedded runtime permits it, and long-running work that can
be resumed safely.

The project is intentionally small at the boundary:

- SwiftUI owns navigation and presentation.
- A deep `TerminalRuntime` owns command execution.
- Pure command parsing, home-path rules, terminal state, tool catalog, and tool
  activation transitions are tested without UIKit.
- Runtime/tool adapters are the imperative shell around that core.

Every embedded OSS input is pinned in
[`docs/oss/embedded-sources.json`](docs/oss/embedded-sources.json). The
resolved Alpine package closure is recorded in
[`docs/oss/alpine-x86-packages.json`](docs/oss/alpine-x86-packages.json), and
the Makefile provides guarded fetch, refresh, package-recording, and validation
targets. PyPI wheels are pinned by both filename and SHA-256, so a version
refresh cannot silently select a different artifact.

The current milestone is a real iSH-derived runtime core behind the
`TerminalRuntime` boundary, a persistent Alpine rootfs, and multiple stateful
local shell sessions. The bundled guest is provisioned with Python, pip,
ffmpeg/ffprobe, aria2c, Bash, Zsh, Vim, and an official uv/uvx release. The
guest tries official `uvx` semantics first; when that Linux executable hits the
known instruction boundary under iSH, the app-owned runner resolves a generic
Python package into an immutable cache. `uvx yt-dlp --help` and a real
`uvx yt-dlp <URL>` download are the first smoke fixtures, not a special runtime
path. Native ARM64 CPython now accepts a narrow, inspected universal
pure-Python wheel lane. In the simulator, `pip install --upgrade yt-dlp certifi`
activates one immutable generation, current yt-dlp downloads the named fixture
to `~/Downloads` with live progress, and the PaperKite-backed VLC harness proves
that an exact-byte handoff plays with changing frames. This shortest native
proof currently uses `python3 -m yt_dlp`; the generic native `uvx` and
`uv tool install`/`upgrade` surfaces remain follow-up work. Native extensions
and source-build backends still report their real incompatibility. The simulator proves shell state,
`apk --version`, generic Python-tool plumbing, the first `uvx` fixture,
shell-created files in Home, interrupt, and relaunch recovery. Home is the guest's `Documents/Home`
directory and is exposed to the Files app with explicit import/export actions;
core tests cover the atomic boundaries, including rejecting imported
directories that contain symbolic links during preflight and after provider
copy, and refusing to export a symbolic link from Home. `GuestPath` keeps the
shell's current directory truthful when it moves outside Home, including
across relaunch. An active command has no app-imposed wall-clock timeout. In
the foreground it can run as long as its provider and iOS process remain
alive. On backgrounding the app requests iOS's bounded grace period, persists
the run, and interrupts on expiration; this is a best-effort lifecycle
handoff, not an indefinite background guarantee. aria2c now receives a
user-owned 0600 starter config; the live simulator gate proves HTTPS progress,
interruption, control-file resume, exact SHA-256, and relaunch persistence. The
iPhone surface now creates sessions with a persistent `+` and switches them
through a centered title menu; the iPad sidebar uses the same registry. Each
session retains its draft, history, cwd, journal, and shell process across
switches and relaunch. The terminal keeps one compact runtime/path status row
instead of repeating session identity in a larger header. The app also has a
first universal icon asset: a dark field with a cyan
command prompt and green readiness mark. Focused hardware-key events now route
history keys while idle and terminal navigation/control bytes while an
interactive guest command runs; ordinary and international-layout text stays
with native text input. The external iSH checkout is not a build or runtime
dependency. Full ANSI terminal emulation, application-cursor mode for
full-screen programs, physical keyboard/device evidence, physical Files
round-tripping, and long-running device jobs remain later slices.

## Quick start

```sh
make test
make simulator-screenshot
make oss-check
make runtime-aria2-proof
make runtime-yt-dlp-vlc-proof
make deploy-iphone
make deploy-ipad
make debug-iphone
```

The default simulator is an iPhone 17 Pro on iOS 26.5. Override it with
`SIMULATOR_NAME`, `SIMULATOR_OS`, or `SIMULATOR_UDID`.

`make runtime-yt-dlp-vlc-proof` is the live network/media gate. It installs the
recorded pure-Python tool set, downloads
`https://www.youtube.com/watch?v=nTFEUsudhfs` into the Files-visible Home, then
finds the companion PaperKite checkout by its
`github.com/pankaj28843/paperkite` origin and reuses its source-built VLC
simulator harness. PaperKite and `~/Personal/Code/OSS/vlc-ios` are proof inputs,
not app build or runtime dependencies.

`make runtime-aria2-proof` is the resumable-transfer gate. It downloads the
official aria2 1.37.0 source archive over HTTPS, interrupts after progress,
resumes the partial transfer, verifies the pinned digest, relaunches the app,
and verifies the same bytes again.

The device deploy targets build, install, and launch on the paired iPhone or
iPad used by the companion Samsung project. Override `IOS_IPHONE_UDID` or
`IOS_IPAD_UDID` when pairing changes. Device deployment needs a local Apple
development-signing setup; override `IOS_DEVELOPMENT_TEAM` if the Apple team on
the machine differs. Simulator validation remains independent of device
signing.

For the runtime boundary, read [architecture](docs/ARCHITECTURE.md). For the
persistent reference checkouts, embedded inventory, and upgrade commands, read
[OSS source and build conventions](docs/OSS.md). For the update safety model,
read [tool updates](docs/oss/tool-updates.md).

The exact physical Files and lifecycle experiment is documented in
[Files and lifecycle smoke](docs/FILES-LIFECYCLE.md).

For the required ChatGPT → original visual download → whole-image and tile
review → implementation → simulator/device loop, read
[design iteration](docs/DESIGN-ITERATION.md).

The reusable repository-level agent workflow is
[iOS Terminal Design Loop](.agents/skills/ios-terminal-design-loop/SKILL.md).
Validate it locally with:

```sh
uv run --with pyyaml python3 \
  ~/.agents/skills/.system/skill-creator/scripts/quick_validate.py \
  .agents/skills/ios-terminal-design-loop
```

This is not an App Store release plan. Device builds are opt-in and require a
local signing identity; simulator builds are the default validation path.
