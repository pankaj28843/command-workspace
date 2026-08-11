# CommandWorkspace agent route

For any UI, visual, product-state, or interaction change, follow the durable
design loop in [docs/DESIGN-ITERATION.md](docs/DESIGN-ITERATION.md) and its
executable repository skill at
[.agents/skills/ios-terminal-design-loop/SKILL.md](.agents/skills/ios-terminal-design-loop/SKILL.md).

- Use `ask-chatgpt --help` and the Ask Agents contract before asking ChatGPT.
- For consequential design decisions, use up to 3–5 fresh conversations with
  distinct review lenses. Use Medium, High, or XHigh for ordinary iteration;
  reserve Pro latency for hard architecture, performance, or falsification
  decisions. Continue the exact conversation for a relevant design follow-up;
  never resend a request that was already dispatched.
- When ChatGPT produces a visual, download the original artifact, inspect the
  whole image, run UI visual reasoning, inspect the selected preview tiles,
  implement one concrete change, and recapture the result.
- Treat generated visuals and ChatGPT answers as design input, not runtime or
  platform proof. Do not claim `uv`, `uvx`, Python, package, lifecycle, or
  device behavior until the corresponding command and boundary are proven.
- After meaningful app progress, run the focused tests and reinstall with
  `make deploy-iphone` and `make deploy-ipad`; the iPad must be unlocked for
  launch.
- Apply `$enforce-engineering-principles` to architecture and module changes.
  Keep modules cohesive and deep, keep orchestration thin, and do not create
  god files that own unrelated policy, I/O, persistence, and presentation.
  Prefer one obvious path over parallel mechanisms; extract a module when a
  responsibility or change cadence becomes independent.
- Keep third-party source checkouts under `OSS_ROOT` and record every used
  source/artifact in `docs/oss/embedded-sources.json` or
  `docs/oss/sources.json` according to whether it ships. For the VLC simulator
  proof, reuse PaperKite only after validating that its Git `origin` resolves
  to `github.com/pankaj28843/paperkite`; never trust the sibling folder name as
  repository identity. The durable gate is `make runtime-yt-dlp-vlc-proof`.
