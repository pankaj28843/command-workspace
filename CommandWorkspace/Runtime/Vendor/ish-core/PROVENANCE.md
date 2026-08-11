# Vendored iSH core

This directory contains the app-owned runtime-core import from the iSH
project. It is kept behind the app’s runtime adapter; the app does not link
to an external checkout at build or run time.

- Upstream: https://github.com/ish-app/ish
- Revision: `7864dd601e615d0fc09b888a93d327f458b25a1d`
- Imported source areas: the complete `emu`, `asbestos`, `kernel`, `fs`,
  `util`, `platform`, `tools`, and `vdso` directories
- Upstream root-level compatibility headers retained: `debug.h` and `misc.h`
- Generated inputs retained for this build: `cpu-offsets.h` and
  `vdso/libvdso.so.elf`
- Deliberately not imported: iSH app UI, File Provider, rootfs payloads,
  hterm/libapps, Linux-kernel submodule, and build output
- Local source modifications: none intended; the Swift/Objective-C adapter
  owns app lifecycle, session policy, and persistence
- Import command: `make vendor-ish-core`, implemented by
  `scripts/sync-ish-core.sh`
- Build reference: `make oss-ish-simulator-build` in the upstream checkout
  produced the same static-library seam before this import

The upstream license texts are retained in `LICENSE.md`, `LICENSE.IOS`, and
`UPSTREAM-README.md`. Any future change to this import must update this record
and be reviewed against the upstream license terms.
