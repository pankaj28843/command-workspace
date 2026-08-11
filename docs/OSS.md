# OSS source and build conventions

All open-source reference projects that we inspect, build, or reuse live under
the permanent local root:

```text
~/Personal/Code/OSS
```

The Makefile resolves this as `OSS_ROOT`, so a different machine can use
`OSS_ROOT=/some/other/checkout/root` without changing checked-in documentation.
Do not put reference checkouts under `/tmp`, inside this repository, or in a
generated Xcode directory.

The complete embedded inventory is the machine-readable
[`embedded-sources.json`](oss/embedded-sources.json). It is the source of
truth for pinned revisions, package versions, licenses, vendor destinations,
rootfs inputs, artifact digests, and Make targets. The Alpine package closure
is recorded separately in [`alpine-x86-packages.json`](alpine-x86-packages.json)
so every resolved `apk` package embedded in the guest has its version,
architecture, license, upstream source URL, and package checksum.
`docs/oss/sources.json` remains the smaller catalog of inspiration/reference
projects, including projects that are never embedded.

## Path and URL resolution

Use two separate identifiers in notes and code:

| Need | Form | Resolution rule |
| --- | --- | --- |
| Upstream source | `https://github.com/ish-app/ish` | Always an absolute URL; it is stable when copied between machines. |
| Local source root | `~/Personal/Code/OSS/ish` | Expand from `OSS_ROOT`; never resolve it from the caller's current directory. |
| File inside a checkout | `ish/README.md` | Resolve relative to the named local source root, not this app's root. |
| File inside this repository | `docs/oss/tool-updates.md` | Resolve relative to the Markdown file that contains the link. |
| Build output | `<checkout>/.build/...` | Keep it beside the checkout; never treat generated output as source. |

In prose, prefer `~/Personal/Code/OSS/<name>/<relative-file>` for a local file
and an absolute upstream URL for the corresponding public source. In scripts,
use `OSS_ROOT` and explicit `<checkout>` variables. A relative link such as
`../README.md` is only for files inside this repository; it must not silently
point at a user's external OSS root.

## Persistent reference checkouts

| Project | Local checkout | Revision used here | Role | Result |
| --- | --- | --- | --- | --- |
| iSH | `~/Personal/Code/OSS/ish` | `7864dd6` | Primary Alpine/i386 user-mode runtime reference | Host build passed; arm64 simulator build and signed simulator launch passed. |
| a-Shell | `~/Personal/Code/OSS/a-shell` | `0a061446` | `ios_system`, Python, WASM, Files/Shortcuts reference | Build attempted; blocked by missing binary XCFramework artifacts. |
| ios_system | `~/Personal/Code/OSS/ios_system` | `7658fcf` | Native ARM64 command-provider source | Whitelisted folders are vendored into the app and built as generated per-command frameworks. |
| Python-Apple-support | `~/Personal/Code/OSS/Python-Apple-support` | `0abb8a4` | Embedded ARM64 CPython build input | Python 3.14 framework and standard library are staged by `make embedded-python-prepare`. |
| uv | `~/Personal/Code/OSS/uv` | `e39e0b2` | uv source/license reference for the pinned PyPI artifact | The current guest artifact is the pinned `uv` musllinux wheel; native iOS feasibility is still a separate probe. |
| yt-dlp | `~/Personal/Code/OSS/yt-dlp` | `fdec00e` | Pure-Python tool source and license reference | The pinned PyPI wheel is extracted into the guest's versioned tool store. |
| certifi | `~/Personal/Code/OSS/certifi` | `f4bc676` | Public TLS root bundle for native Python tools | The 2026.7.22 universal wheel filename and SHA-256 are recorded; native installs activate it transactionally beside the requesting tool. |
| VLC for iOS | `~/Personal/Code/OSS/vlc-ios` | `12cd503` | Download-to-player acceptance harness | The clean source checkout builds the simulator VLC used by the playback proof; it is not linked into CommandWorkspace. |
| apk-tools | `~/Personal/Code/OSS/apk-tools` | `3174f53` | Alpine package-database format authority | Inspection confirms the distinct package-metadata hash and repository-commit fields; it is not linked into the app. |
| Alpine Linux | no distribution source checkout required | `3.22.5` + SHA-256 | Linux compatibility rootfs and package source | The minirootfs archive is pinned; the resolved package closure is recorded and checked for drift. |
| Termius | none | n/a | UX/reference only; not an OSS checkout | Do not treat it as a runtime dependency. |

The iSH checkout is GPL-licensed and also contains an iOS-specific license
undertaking. CommandWorkspace does not link against that external checkout at
build or run time. The app owns a reviewed source snapshot under
`CommandWorkspace/Runtime/Vendor/ish-core`, and its static library is built from
that snapshot. Any capability we adopt remains behind the app's adapter and
must be reviewed against the upstream license terms.

a-Shell's own `downloadFrameworks.sh` was attempted in its persistent checkout.
SwiftPM downloaded part of the artifact set but then failed with a GitHub
Keychain credential error; no a-Shell app was installed from that incomplete
build. The checkout and its `.build/` diagnostics are intentionally retained
for follow-up debugging.

The separate `ios_system` checkout is the first native-lane reference. Its
BSD-3-Clause core exposes an iOS-native command dictionary and stream context;
it does not launch Linux ELF files or provide a normal `fork`/`exec` model.
The core target was built locally with both `iphoneos` and
`iphonesimulator`, and the resulting slices were inspected with `lipo`. This
proves a viable ARM64 link boundary, not that every command framework or
interactive shell is already integrated into CommandWorkspace. The persistent
checkout and its generated build output remain outside the app; the selected
source and license are imported under the app's vendor path through the
checked-in command-family manifest.

The upstream `ios_system` checkout also names a `wasm3` nested submodule. The
current folder whitelist retains the parent repository's adapter source but
does not import or build that nested checkout; this deliberate exclusion is
recorded in the vendored provenance file.

## Inventory and upgrade commands

On a new machine, fetch the inspectable OSS checkouts and verify the complete
inventory before building:

```sh
make oss-fetch
make oss-check
```

To upgrade one component, update its `revision` or `version` in
`docs/oss/embedded-sources.json`, or use the guarded Make wrapper for a clean
checkout:

```sh
make oss-update COMPONENT=yt-dlp REF=2026.07.04
```

The wrapper refuses a dirty checkout, fetches the requested ref, pins its
resolved commit, and updates the manifest atomically. For a package-only
version or rootfs artifact metadata change, pass `VERSION=...`, `ARCHIVE_URL=...`,
or `SHA256=...`. For a PyPI artifact update, pass the selected wheel filename
and its SHA-256 as `WHEEL_NAME=... WHEEL_SHA256=...`; the guest bootstrap refuses
to install a different wheel. Then run the narrow refresh target and validation:

```sh
make oss-refresh-ios-system
make oss-refresh-python
make oss-refresh-uv
make oss-refresh-yt-dlp
make oss-refresh-certifi
make oss-check
```

`oss-refresh-guest` rebuilds the pinned Alpine rootfs and all of its declared
package/artifact inputs, then records the complete resolved package closure with
`oss-record-guest-packages`; both guest refresh targets force
`ROOTFS_REFRESH=1`, so an existing rootfs cannot turn a requested refresh into
a no-op. `oss-refresh-all` runs the full dependency sequence.
If a rootfs was rebuilt outside Make, run `make oss-record-guest-packages` before
`make oss-check` so the checked-in package lock describes the artifact being
used.
The sync scripts consume the manifest rather than carrying a second hidden
revision or folder list. A source refresh therefore changes a checked-in pin,
the generated/vendor output, and the checked-in package/provenance records
together; the capsule status records the validation output.

## Reproducible commands

```sh
# iSH: host runtime and signed simulator app
make oss-ish-host-build
make oss-ish-simulator-launch

# a-Shell: fetch its declared artifacts, then build/install when available
make oss-ashell-frameworks
make oss-ashell-simulator-install

# Current native Python download followed by source-built VLC playback
make runtime-yt-dlp-vlc-proof
```

The VLC gate reuses the companion PaperKite repository's proven simulator
harness. Its local folder name is not trusted: the adapter resolves or accepts
a checkout only when `origin` is `github.com/pankaj28843/paperkite`, then
records the PaperKite commit and harness digest in the evidence report. If VLC
is absent, PaperKite's `scripts/oss-vlc-ios-simulator` builds and installs it
from the clean commit-pinned checkout under `OSS_ROOT`; an already installed
matching development app avoids an unnecessary rebuild. PaperKite and VLC are
development proof inputs, never CommandWorkspace app build dependencies.

## Automated source and guest imports

The app does not use a Git submodule or a hand-maintained copy operation. The
source import is pinned to one iSH revision and whitelists complete upstream
directories: `emu`, `asbestos`, `kernel`, `fs`, `util`, `platform`, `tools`,
and `vdso`. New files inside those directories flow into the next intentional
sync automatically. The two root-level headers required by iSH's layout and
the generated build inputs are handled as compatibility inputs and recorded in
the vendored provenance file.

```sh
make oss-ish-host-build
make vendor-ish-core
make runtime-bootstrap
```

`runtime-bootstrap` keeps the Alpine minirootfs archive in `.build/`, verifies
its pinned SHA-256, and runs iSH's `fakefsify` into the app's rootfs resource.
An existing rootfs is preserved unless `ROOTFS_REFRESH=1` is explicitly set;
refreshes move the previous rootfs into `.build/rootfs-recovery/` before
activation. The exact Alpine URL and checksum are in
`scripts/bootstrap-alpine-rootfs.sh`.

The default guest package request is
`python3 py3-pip ffmpeg aria2 bash zsh vim`; Alpine resolves that request into
the full closure listed in [`alpine-x86-packages.json`](alpine-x86-packages.json).
Provisioning runs `apk update` and `apk add` inside the staged guest, writes a
package lock, and then activates the finished `meta.db` plus `data/` tree as
one rootfs. DNS bootstrap uses `1.1.1.1` and `8.8.8.8`. Because the Alpine
`uvx` entry point is not reliable in the iSH-derived x86 guest: the bundled
Alpine `uv tool run` executable currently crashes under emulation. The
bootstrap therefore adds the repository-owned `/usr/local/bin/uvx` bridge.
`uvx <tool> ...` keeps official uvx semantics first. If that executable exits
with the observed illegal-instruction status under iSH, the repository-owned
runner resolves the requested package generically, stages it with pip into a
versioned cache under Home, validates distribution metadata and console entry
points, and atomically activates the release. A bundled pure-Python package
may seed the first run; yt-dlp is the first such seed and smoke fixture. The
guest defaults yt-dlp to its Android extractor client because the web client
asks for JavaScript challenge solving that is not reliable in the x86
emulator; `make runtime-yt-dlp-proof` proves a real small YouTube download.
Packages with native extensions or source-build requirements report their
actual compatibility result. No command branch is reserved for yt-dlp.

On first provision, the app offers `~/.aria2/aria2.conf` at mode 0600 through
the generic managed-Home-default installer. The seed contains only an explicit
guest CA bundle, enabled certificate checking, and `async-dns=false`. The DNS
setting is a measured iSH workaround: c-ares returned no address for the live
GitHub proof while synchronous lookup succeeded with the same resolver. aria2
keeps its own resume, collision, allocation, and progress defaults; the live
proof supplies a shorter summary interval as a test-only flag. Existing or
edited config is never overwritten, and deleting an offered seed is treated as
an opt-out. Run `make runtime-aria2-proof` for the interruption, HTTP Range,
digest, and relaunch gate.

The bootstrap also carries `scripts/fixtures/cw-proof` as a repository-owned
`py3-none-any` wheel. The simulator proof installs that wheel with
`python3 -m pip --target` into Home and imports it after relaunch. This proves a
bounded pure-Python wheel path without claiming that arbitrary native wheels or
source-build backends work in the iSH guest.

The package catalog is data-driven at the bootstrap boundary. Change
`ROOTFS_PACKAGES` for a refresh, then verify the resulting
`etc/commandworkspace-packages.txt` and smoke commands before changing the UI
catalog or runtime capability report.

The checked-in package inventory is a post-resolution drift gate, not a claim
that Alpine's release repositories are immutable snapshots. Schema 2 records
both APK's uppercase `C` package-metadata hash and lowercase `c` repository
commit using the meanings defined by apk-tools. A refreshed closure that differs
from the checked-in rootfs fails `make oss-check` until reviewed and recorded.

The current vendored-source record is
[`PROVENANCE.md`](../CommandWorkspace/Runtime/Vendor/ish-core/PROVENANCE.md).

The app's Makefile is the durable command surface. If a reference project
needs a local patch, keep that patch in a clearly named checkout branch or a
documented patch file; do not modify upstream files invisibly and then call the
result reproducible.
