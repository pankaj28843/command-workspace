# aria2 source selection

Research date: 2026-08-11

## Selected sources

| Source | Why it governs the decision |
| --- | --- |
| [aria2 manual](https://aria2.github.io/manual/en/html/aria2c.html) | Canonical configuration lookup, TLS, continuation, allocation, progress, DNS, and control-file behavior. |
| [aria2 releases](https://github.com/aria2/aria2/releases/latest) | Upstream release identity and source artifact. |
| Checked-in Alpine package inventory | Observed guest package version and dependency closure after rootfs resolution; this detects drift but does not pin the repository input. |
| Live simulator proof | Resolves iSH-specific behavior that upstream documentation cannot predict. |

`search-techdocs` has no aria2 tenant, so the official project manual was
captured through the critical web-research path. The current upstream release
is 1.37.0; Alpine supplies 1.37.0-r1 in the pinned rootfs closure.

## Decisions

- Seed `~/.aria2/aria2.conf` through the generic managed-Home-default installer,
  with mode 0600 and no overwrite of user-created or edited files.
- Keep certificate verification enabled and name the guest CA bundle explicitly.
- Keep the managed seed deliberately small: explicit CA bundle, certificate
  checking, and the measured DNS compatibility setting. Download policy such
  as continuation, allocation, splitting, and summary cadence belongs to the
  invoking command or to user-owned configuration.
- Set `async-dns=false`: the first simulator run failed in c-ares with “No
  address returned” while synchronous resolution succeeded against the same
  guest resolver and URL. This is a measured iSH compatibility setting, not an
  upstream aria2 recommendation.
- Keep aria2 in the Linux compatibility lane until a native port shows measured
  value large enough to justify its dependency and maintenance cost.

## Proof artifact

- URL: `https://github.com/aria2/aria2/releases/download/release-1.37.0/aria2-1.37.0.tar.xz`
- Size: 1,705,256 bytes
- SHA-256: `60a420ad7085eb616cb6e2bdf0a7206d68ff3d37fb5a956dc44242eb2f79b66b`
- Observed behavior: HTTPS progress, Control-C interruption, retained partial
  file and `.aria2` control file, an actual resume request containing `Range:
  bytes=1196032-1705255`, completion to the exact digest, and the same bytes
  after app relaunch. The interrupted file was 1,196,311 bytes and the final
  file was 1,705,256 bytes.

This is positive-path TLS evidence for one GitHub HTTPS artifact. It does not
establish every certificate-validation edge case in Alpine's aria2/GnuTLS
stack, and it does not establish execution while iOS has suspended the app.
