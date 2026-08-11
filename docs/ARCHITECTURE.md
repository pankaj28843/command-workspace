# CommandWorkspace architecture

CommandWorkspace is a standalone iOS app. The checkouts under
`~/Personal/Code/OSS` are inspection and build references only; they are never
inputs to this app's Xcode target.

## The boundary

The app has one small host layer and pluggable execution providers.

The host owns:

- command tokenization and execution planning;
- one registry of logical sessions, each with cwd, environment, history, and
  transcript;
- logical processes and lifecycle events rather than Darwin PID promises;
- the canonical home and explicit external Files mounts;
- job journaling, cancellation, restart classes, and recovery;
- one tool manifest/catalog and one payload transaction path;
- diagnostics, provenance, and capability reporting.

Providers own how a planned command executes:

- native adapters for small host-integrated commands;
- embedded CPython for Python tools;
- bounded WASI/WASM utilities where their I/O limits are acceptable;
- an isolated Linux compatibility provider for unmodified Linux programs and
  Alpine package behavior.

The host speaks to providers through a narrow request/result/event contract.
Core code must not include provider-specific headers or depend on an external
checkout path.

## Runtime sequence for the POC

The project keeps the user's Unix goal intact while reducing risk in a
deliberate order:

1. Keep the native session, home, transcript, and tool-manifest boundary
   executable through the embedded Alpine guest.
2. Prove a persistent shell session: commands share environment and working
   directory, output is streamed, and Ctrl-C has a provider-owned lifecycle.
3. Prove the durable home/Files mapping and guest package lifecycle.
4. Keep the Python lane generic: the bundled rootfs carries an official uv/uvx
   release and a package-shaped fallback runner. Official uvx owns the normal
   path. If the guest executable cannot execute under the iSH instruction
   boundary, the fallback resolves the requested package, installs it into a
   versioned cache with pip, finds its declared console entry point, and runs
   it without a per-tool branch. The first smoke fixture is
   `uvx yt-dlp --help`, followed by a live `uvx yt-dlp <URL>` download. The
   native ARM64 CPython lane separately accepts only staged, inspected
   universal pure-Python wheels. Its first live proof installs current yt-dlp
   and certifi into an immutable generation, relaunches into that generation,
   and runs `python3 -m yt_dlp` against the named fixture. Native extensions or
   source-build backends remain a truthful compatibility result, not an
   implicit promise; the native `uvx` command surface is still open.
5. Keep two execution lanes. The app is ARM64, but an ARM64 Alpine rootfs is
   still a Linux ELF userland requiring a Linux loader and syscall layer; it
   would not become native merely by changing the Alpine archive. The current
   iSH-derived lane is an i386 Alpine compatibility island using usermode x86
   emulation and syscall translation. The fast lane is a separately vendored
   iOS-native command provider, beginning with the BSD-licensed `ios_system`
   family and an embedded ARM64 Python interpreter. Both lanes implement the
   same `TerminalRuntime` contract; the renderer and UI do not know which lane
   ran a command.
6. Keep every embedded OSS input in `docs/oss/embedded-sources.json`, including
   its exact source pin or artifact digest, license files, vendor/build output,
   and Make refresh targets. The resolved Alpine package closure is recorded in
   `docs/oss/alpine-x86-packages.json`; a source refresh is incomplete until
   `make oss-check` passes.
7. Add FFmpeg/ffprobe, aria2, and future native command families through the
   same manifest/provider boundary, not through separate UI or update
   mechanisms.

Python-Apple-support's platform configuration also serves host-side
cross-build environments, where pip must be able to spawn build tools. An
in-process iOS app cannot provide that child-process model. The embedded
adapter therefore restores CPython's iOS setting after initialization:
`subprocess.Popen` reports `ENOTSUP`, allowing optional executable probes to
fall back normally instead of reaching a missing `_fork_exec`. This is a
runtime-wide platform correction, not a yt-dlp branch.

The iSH experiment is an explicit compatibility island. It is not an excuse
for the app to depend on `/Users/.../OSS/ish`, and it does not make the app an
iSH fork by default.

## Home and Files

There is one canonical user home. Terminal paths, Home view paths, package
state, caches, and output locations must declare whether they are user data,
runtime data, or temporary data. Files document-picker URLs are explicit
capabilities; they are not silently converted into permanent shell paths.

The current POC shape is:

```text
user home       -> Documents/Home
guest HOME      -> /home/workspace mounted directly to Documents/Home
runtime data    -> Application Support/CommandWorkspace/GuestRoot
session catalog -> Application Support/CommandWorkspace/Sessions.json
session journal -> Application Support/CommandWorkspace/Sessions/<UUID>/Session.json
temporary data  -> iOS temporary storage
Files exchange  -> explicit import/export through the Documents/Home boundary
```

`HomePath` addresses only user data below the guest home. `GuestPath` is the
single current-directory value used by the runtime and journal, so a shell can
move to `/tmp` without weakening Home containment. The native guest mount maps
`/home/workspace` to the same `Documents/Home` URL the Home screen lists. The
app declares that Documents directory to the Files app. Import uses a
security-scoped picker URL, stages the item, and moves it into Home without
overwriting an existing entry. Directory imports containing symbolic links are
rejected during preflight and the copied staging tree is checked again before
activation, so an imported tree cannot carry an escape path into Home. Export
hands an existing regular Home file to the system document picker and rejects
symbolic links even when they resolve within Home. The journal is JSON written
atomically; relaunch turns
any saved running/stopping run into `interrupted` before the UI observes it.

Tool-owned starter files use `HomeSeedInstaller`, not ad hoc provisioning.
Each seed has a contained relative path and exact generated content recorded
under Application Support. A missing seed is created atomically, an untouched
generated seed may be upgraded, and a user-created or edited file is preserved.
The current seed is `~/.aria2/aria2.conf`, written with mode 0600. This same
boundary is available to future tools without giving the app ownership of the
rest of Home.

The terminal keeps the complete journal for persistence and later transcript
features, but the current view renders only the newest three runs and at most
2,048 characters of each transcript. Oversized output preserves its beginning
and end with an omission marker. This is a presentation bound, not data loss.

The focused native composer has one app-owned command-history model, one
compact accessory strip, and one hardware-key adapter. At an idle prompt,
Up/Down navigate submitted commands, Escape clears pending text, and native
editing owns ordinary characters. While an interactive guest command starts
or runs, arrows and editing keys become terminal control sequences, Return
sends a carriage return, and Unix Control combinations become control bytes.
Input arriving before the provider exposes its stream is buffered and flushed
in order. Native commands and the current embedded-Python provider explicitly
report no interactive input, so the UI never advertises a dead stdin field.
Command shortcuts and ordinary layout-aware text remain in the native responder
chain; Option-as-Meta is deferred until it is an explicit preference.

This adapter currently emits normal xterm cursor sequences. It does not yet
track DECCKM application-cursor mode, bracketed paste, terminal resize, or raw
full-screen rendering, so Vim is not claimed usable yet.

The session also has one shell profile selected from the executables bundled in
the guest: POSIX `sh`, Bash, or Zsh. The profile is part of the journal, old
journals default to `sh`, and the profile can be changed only before the
persistent shell session starts. The native runtime receives the selected
guest path rather than a host executable path, keeping the app independent of
the OSS inspection checkouts.

## Session ownership

`TerminalSessionRegistry` owns one ordered catalog, the selected session ID,
and a `TerminalStore` per session. Creation allocates a stable UUID and a new
store/runtime/journal graph. Selection changes only presentation; it does not
replace the store or interrupt its command. Rename and selection are persisted
atomically. Close shuts down an idle runtime, removes its catalog entry, and
always leaves at least one session. App lifecycle notifications fan out to all
stores so a hidden running session receives the same honest continuation and
recovery handling as the visible one.

The catalog is stored in `Sessions.json`; each journal lives below
`Sessions/<UUID>/Session.json`. On first launch after this change, the old
top-level `Session.json` is copied into the first session and retained as a
non-destructive fallback. A malformed catalog is rejected rather than partly
loaded.

Provider isolation follows the narrowest truthful boundary:

- the iSH-derived guest has one shared kernel and root mount, with one shell
  task, PTY, PID route, cwd, and output stream per terminal session;
- ios_system receives a distinct stable session identifier per store and
  establishes the Files-backed Home before creating that context;
- embedded CPython remains process-global, so only one Python command may own
  it at a time. A second session receives `EBUSY` instead of racing Python
  globals, file descriptors, or package activation.

This keeps ordinary Alpine sessions concurrently useful while making the
current native-Python limit explicit and recoverable.

## Tool and payload updates

Native code arrives with an app build. Mutable runtime and tool payloads use a
single transaction protocol:

1. download into staging;
2. validate manifest, digest, size, ABI, and provenance;
3. materialize an immutable version;
4. atomically change the active-version pointer;
5. retain the previous version for rollback and garbage collection later.

The embedded-Python store applies this protocol to complete site-package
generations under `Documents/Home/.commandworkspace/python`. A transaction
starts as a copy of the active generation, so installing one dependency cannot
drop unrelated tools. Before activation, executable UTF-8 package data is made
inert; malformed command launchers, startup hooks, symlinks, native-library
suffixes, and executable signatures remain rejected. The active generation is
never edited in place.

Jobs pin the payload digest they start with. App upgrade, runtime update, and
user package changes have separate ownership and recovery rules. No updater
may replace or reconstruct the user's home from an older runtime snapshot.
The checked-in embedded OSS inventory is the source of truth for build inputs;
the app does not infer provenance from whatever happens to be installed in an
external checkout.

## What this architecture does not claim yet

The simulator currently proves a persistent embedded shell, `apk --version`,
the generic guest uv/uvx fallback boundary with a first yt-dlp fixture, a
native pure-Python tool generation installed with pip, shell-created Home
files, foreground stdin, interrupt, and relaunch recovery against the bundled
rootfs. The foreground runtime has no host wall-clock timeout. aria2 1.37.0-r1
uses a Home-owned starter configuration and a live gate proves HTTPS progress,
Control-C, retained partial/control files, exact-byte resume, and relaunch
verification. The native ARM64 lane downloads the exact named YouTube fixture with
visible progress into `Documents/Home/Downloads`; ffprobe confirms H.264/AAC
media, and the PaperKite-backed source VLC harness proves six changing playback
frames after an exact-byte sandbox handoff. The host iSH runtime proof also
downloads the fixture through the same generic guest `uvx` path. Core tests also cover Home import/export,
atomic session recovery, and the injectable background-execution lease. When
an active command enters the background, the app requests iOS's bounded
background grace period; expiration requests an interrupt and the journal
keeps recovery truthful. This is a best-effort handoff, not an indefinite
background guarantee. Apple documents this UIKit assertion as limited time;
deferred background processing is system-scheduled, and background URLSession
is a separate transfer architecture. Interactive Files round-tripping,
hardware-keyboard and lifecycle behavior on physical devices, plus full-screen
terminal programs, remain acceptance gates rather than implied capabilities.

The next implementation slices are generic uv/uvx routing over the native
Python boundary, a measured isolation strategy for process-global Python and
pip state, same-artifact native-versus-guest benchmarks, raw PTY
input/full-screen behavior, physical Files/lifecycle and bounded-background
evidence, and broader mutable package update recovery. The shell selector,
multi-session registry, and first app-owned keyboard path are proven at the
simulator boundary; they are not yet physical-device evidence.

The physical experiment and evidence fields are defined in
`docs/FILES-LIFECYCLE.md`; a signed install without a successful launch is not
device behavior evidence.
