# ARM64 native fast lane

Date: 2026-08-11

## Decision

Keep the product as a two-lane terminal:

- The Linux compatibility lane stays iSH-derived and runs the pinned Alpine
  i386 rootfs through usermode x86 emulation and syscall translation. It is
  the lane for `apk`, Bash/Zsh, arbitrary Linux ELF programs, and Linux wheel
  compatibility.
- The fast lane is compiled and linked for iOS ARM64. It is for command
  families that can operate inside the iOS sandbox without a Linux loader or
  Linux syscall ABI. It must implement the same host runtime event contract.

An ARM64 Alpine archive is not the native fast lane. It would change the
guest instruction set, but it would still be Linux ELF code requiring a Linux
loader and syscall implementation. The iSH code presently in the app is
specifically an x86 compatibility island; changing its rootfs architecture
without a matching ARM64 Linux execution provider would be a different
runtime project, not a speed optimization.

## Evidence

The headed web-research pass is archived at
`tmp/research-web-critical/arm64-native-fast-lane/` while this worktree is
active. Its selected primary sources are:

- [iSH](https://github.com/ish-app/ish): describes Linux on iOS as usermode
  x86 emulation plus syscall translation, and documents the threaded
  interpreter used to improve emulator dispatch.
- [a-Shell](https://github.com/holzschu/a-shell): uses native iOS command
  libraries and an embedded Python lane; its README documents the boundary
  that pure-Python packages are materially easier than packages requiring
  native extension builds.
- [ios_system](https://github.com/holzschu/ios_system): provides an iOS-native
  command dictionary, per-command frameworks, and stream context instead of
  normal `fork`/`exec` semantics. Its license is BSD-3-Clause.
- [uv platform policy](https://docs.astral.sh/uv/reference/policies/platforms/):
  documents uv's supported executable platforms; iOS application targets are
  not interchangeable with Linux wheel targets.
- [uv Python policy](https://docs.astral.sh/uv/reference/policies/python/):
  records the Python versions uv supports and informs the package lane.
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) and
  [Ghostty](https://github.com/ghostty-org/ghostty): terminal renderer
  references, not process runtimes. [gterm](https://github.com/madeye/gterm)
  shows an iOS/libghostty integration shape.
- [Rust platform support](https://forge.rust-lang.org/release/platform-support.html):
  confirms that Rust iOS targets describe library compilation and do not make
  a Linux executable an iOS process.

The separate reference checkout at
`~/Personal/Code/OSS/ios_system` is pinned in `docs/OSS.md`. On this machine,
its `ios_system` core target built successfully for `iphoneos` with an `arm64`
slice and for `iphonesimulator` with `arm64` and `x86_64` slices. The build
proves a linkable native command-provider seam; it does not yet prove that
CommandWorkspace has integrated the framework or its command families.

## Consequences

The provider choice belongs below `TerminalRuntime`, not in SwiftUI. The tool
manifest can later record which provider owns a command and which proof exists.
The first native import should be a checked-in, license-complete source import
of the smallest useful `ios_system` core and selected command families. The
import must be automated by whitelisted upstream folders, as with the iSH
import, and must never make the external `OSS_ROOT` checkout a build input.

Native Python is a later lane. It can accelerate pure-Python `uvx` tools, but
it does not make arbitrary native Python wheels or source builds work on iOS.
The Linux lane remains necessary for package-manager and ELF compatibility.

## Open proof

The next implementation slice is to vendor the native core and one command
family behind a provider adapter, then prove identical stdout/stderr/status
events and Home mapping on simulator and device builds. Until that happens,
the app must describe the native lane as planned/reference-backed rather than
available.
