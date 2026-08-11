# Design iteration contract

This is the project’s repeatable loop for UI and product-state work. It keeps
visual polish tied to a useful terminal behavior and makes generated design
references inspectable rather than decorative.

## 1. Ask for critique and proposals

Inspect the current source, screenshot, tests, and active capsule slice first.
Verify the local Ask ChatGPT surface before sending anything:

```sh
ask-chatgpt --help
ask-chatgpt ask --help
cdp --browser-mode headed pages --json
ask-chatgpt auth refresh --json
ask-chatgpt capabilities refresh --json
```

For a consequential design decision, use up to three to five fresh
conversations, each with a different job: product cutline, iPhone interaction,
iPad composition, terminal/session ergonomics, or visual identity. Use
Medium, High, or XHigh for ordinary iteration; reserve Pro for hard
architecture, performance, or falsification decisions where its latency buys
something material. Attach the current screenshot or exact source packet. Use
one send per conversation.
If a pre-send capability failure is explicitly marked retry-safe, repair the
selection or auth state and retry once; otherwise preserve the failure and do
not resend.

When a critique is useful, continue that exact conversation for a concrete
proposal rather than starting a disconnected paraphrase:

```sh
printf '%s' 'Turn the critique into concrete screen and app-state contracts.' |
  ask-chatgpt conversations continue <conversation-id> --stdin \
    --thinking high --model current --json --timeout 40m
```

ChatGPT is a design collaborator. Its output must not be used as proof of
Apple APIs, runtime support, licensing, or device behavior.

## 2. Retrieve the visual at full fidelity

When an image is generated, download the original artifact before reviewing or
implementing it. Prefer the exact named artifact path returned by ChatGPT:

```sh
ask-chatgpt conversations download-artifact <conversation-id> \
  --filename <artifact-name> \
  --output .artifacts/design/<artifact-name> --json
```

If the result is an image attachment without a named artifact, use the exact
headed ChatGPT target owned by that request and its original/download action;
do not substitute a browser screenshot or thumbnail. Verify the downloaded
file’s type, dimensions, and byte size. Keep generated references under
`.artifacts/` or the capsule’s artifact directory; do not add them to the app
bundle unless the implementation explicitly consumes them.

## 3. Review whole image, preview, and tiles

Look at the complete downloaded image first so composition, hierarchy, and
negative space are understood. Then run the visual-reasoning ladder:

```sh
uv run --with pillow \
  ~/.agents/skills/ui-visual-reasoning/scripts/visual_reasoning_sheet.py \
  .artifacts/design/<image> \
  --goal '<one concrete optimization goal>' \
  --out-dir .artifacts/ui-visual-reasoning/<iteration>

jq '{goal, grid, previewMinEdge,
  firstImage: (.screenshots[0] | {file, contactSheet, blankTileCount,
    previews: [.previews[] | {scale, pixelSize, byteSize, file}],
    tiles: [.tiles[] | {id, blankScore, normalizedBounds}]})}' \
  .artifacts/ui-visual-reasoning/<iteration>/report.json
```

Use the smallest preview that answers the global question, inspect the contact
sheet, then inspect only the selected tile variants needed to resolve the
question. Use `view_image` on the complete source and the selected previews or
tiles; do not review only a thumbnail or every tile indiscriminately. Record a
short rework brief with evidence, required changes, preserved elements, and the
next check.

## 4. Implement one meaningful change

Translate the brief into one product-visible change. Prefer a deep terminal
module and a small SwiftUI surface over placeholder cards or decorative
dashboard work. Write a focused behavior test first when a deterministic
contract exists, confirm red, implement the smallest green change, then run
the relevant full suite.

Recapture the app with:

```sh
make test
make simulator-screenshot
make visual-reasoning \
  SCREENSHOT=.artifacts/screenshots/commandworkspace-iphone.png \
  GOAL='<same optimization goal>'
```

Compare the whole new screenshot with the reference and the prior report. A
visual change is not accepted if it makes the terminal less useful, hides
truthful runtime state, or introduces unexplained empty space.

## 5. Reinstall for device feedback

Every meaningful vertical slice ends with the private device loop:

```sh
make deploy-iphone
make deploy-ipad
```

These targets build, development-sign, install, and launch on the paired
devices used by the companion project. The iPad must be unlocked before the
launch step. If a device is unavailable or locked, report the exact boundary;
do not call the deployment proven from a simulator run.

The current product priority is a real local shell session: visible target,
workspace, process, path, live input/output, scrollback, and honest lifecycle
state. Generated icon work follows that useful interaction rather than
replacing it.
