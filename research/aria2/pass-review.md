# aria2 research review

Status: sufficient for the guest aria2 configuration and simulator resume
proof; physical-device lifecycle evidence remains open.

- Primary authority: official aria2 manual and release repository.
- Query families covered: config ownership, TLS verification, CA roots, DNS,
  progress, continuation, allocation, control files, APK database provenance,
  and release freshness.
- Counterexample tested: asynchronous DNS failed inside the embedded iSH guest;
  synchronous DNS passed without changing the URL, CA bundle, or resolver.
- Safety evidence: the minimal generated seed is installed atomically at 0600,
  exact untouched defaults may upgrade, and user-created, edited, or
  deliberately deleted configs survive.
- Runtime evidence: `make runtime-aria2-proof` interrupts and resumes an HTTPS
  source release, proves the second request used `Range:
  bytes=1196032-1705255`, verifies the exact digest, relaunches the app, and
  verifies it again. The UI assertion is scoped to the latest run's output and
  exact `exit 0` status, so echoed command text cannot satisfy the proof.
- Remaining evidence: paired-device networking, suspension/return behavior,
  low-storage failure, and recovery while an app update changes generated
  defaults.

The proof establishes positive-path HTTPS transfer, resumability, and data
integrity. It neither proves exhaustive TLS-validation behavior nor implies
that an arbitrary guest process can execute indefinitely while iOS suspends
the app. The package inventory is a post-resolution drift gate, not an
immutable Alpine repository snapshot.
