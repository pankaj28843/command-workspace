# Tool updates and app updates

Installed tools never live in the application bundle. The bundle may be
replaced by an Xcode/device app update, while the application container's
private container data remains the owner of the tool store.

The host separates user-visible Home data from private runtime state:

```text
Documents/Home/
  .commandworkspace/python/
    active.json
    versions/<generation>/...
    cache/...

Application Support/CommandWorkspace/
  Tools/
    <tool-id>/versions/<version>/...
  Tools/activation.json
```

An update is a small transaction:

1. copy the downloaded/signed payload into a version-specific staging folder;
2. hash the complete payload and write its immutable `release.json`;
3. move the verified staging folder to its immutable version folder;
4. atomically replace `activation.json` with the new active pointer;
5. retain the previous pointer and version for rollback.

The old pointer is still authoritative if the process stops before step 4. A
new pointer is authoritative only after its complete version directory exists.
On launch, the runtime checks the pointer, the payload digest, and the runtime
ABI before executing anything. A newer app build therefore cannot silently run
an incompatible tool, and an interrupted update cannot destroy the previous
working version.

The download/package-manager layer must produce a `ToolRelease`; it must not
write activation state itself. Native executable releases must come from the
bundled or explicitly trusted signed catalog. Arbitrary downloaded native code
is not a supported update path. Pure-Python tools may have a separate package
cache, but the same versioned activation and compatibility rules apply.

For embedded Python, every install transaction begins with a copy of the
currently active generation. pip writes only to that staging generation;
validation then removes execute bits from inert UTF-8 package data and rejects
startup hooks, symlinks, native payloads, malformed launchers, and executable
signatures. `active.json` changes only after the complete generation passes.
Installing or upgrading one distribution therefore cannot erase unrelated
packages, and a failed activation leaves the previous generation untouched.

The checked-in OSS inventory records reproducible baseline wheels, including
yt-dlp and certifi filenames and SHA-256 values. A user-requested `--upgrade`
may resolve a newer universal wheel, but it still enters through the same
staging and activation policy; the recorded source checkout and baseline are
updated before calling that newer result reproducible.

The implementation and focused tests are in
`CommandWorkspace/Core/ToolUpdate.swift` and
`CommandWorkspaceTests/CoreTests.swift`.
