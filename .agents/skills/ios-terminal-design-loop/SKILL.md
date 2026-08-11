---
name: ios-terminal-design-loop
description: >
  Drive tested visual and interaction iterations for CommandWorkspace’s iPhone
  and iPad terminal UI. Use when changing terminal screens, session states,
  icons, visual language, or product interaction design, especially when a
  Termius-quality reference, ChatGPT critique, generated image, or screenshot
  review is involved. Skip for backend-only changes with no user-visible state.
---

# iOS Terminal Design Loop

Use this skill to turn a design critique or visual reference into one useful,
verified product change. The detailed human-facing rationale is in
`docs/DESIGN-ITERATION.md`; this file is the executable agent contract.

## Guardrails

- Read the active plan-capsule slice, the current UI source, tests, and the
  latest screenshot before proposing a redesign.
- Treat ChatGPT answers and generated images as design input, never as proof of
  Apple behavior, runtime support, licensing, or device behavior.
- Do not copy proprietary UI. Borrow the information model of serious terminal
  clients: target, workspace, session, process, path, and truthful state.
- Do not add dead controls, fake capabilities, or decorative dashboard cards to
  compensate for missing terminal behavior.
- Do not claim Python, `uv`, `uvx`, package installation, background work, or
  device launch until its actual evidence boundary passes.

## Review wave

For a consequential visual or interaction decision:

1. Run `ask-chatgpt --help` and `ask-chatgpt ask --help`.
2. Run `cdp --browser-mode headed pages --json`; if ChatGPT auth or capability
   evidence is stale, run `ask-chatgpt auth refresh --json` and
   `ask-chatgpt capabilities refresh --json`.
3. Ask up to three to five fresh, independent ChatGPT conversations, with
   distinct lenses such as product cutline, iPhone ergonomics, iPad
   composition, terminal/session behavior, and visual identity. Use Medium,
   High, or XHigh for ordinary iteration; reserve Pro for hard architecture,
   performance, or falsification decisions. Attach the exact screenshot or
   source packet.
4. If a pre-send selection failure says `retry_safe: true`, repair the
   selection/auth state and retry that lane once. A dispatched request is never
   resent.
5. Continue the exact conversation when a critique needs concrete follow-up
   screen/state proposals:

   ```sh
   printf '%s' 'Turn the critique into concrete screen and app-state contracts.' |
     ask-chatgpt conversations continue <conversation-id> --stdin \
       --thinking high --model current --json --timeout 40m
   ```

Read every terminal answer in full. Keep only evidence-backed findings in the
implementation brief; record failed or incomplete lanes without treating them
as agreement.

## Generated visual path

When ChatGPT’s verified capabilities expose the image tool, request one
focused icon or screen reference with `--tool create-image`. If the tool is
not exposed, record the limitation and do not invent a generated result.

When a visual exists:

1. Download the original artifact, not a screenshot of a thumbnail:

   ```sh
   ask-chatgpt conversations download-artifact <conversation-id> \
     --filename <artifact-name> \
     --output .artifacts/design/<artifact-name> --json
   ```

   For an image-only result with no named artifact, use the exact headed target
   owned by that request and its original/download action. Verify file type,
   dimensions, and byte size.
2. Inspect the complete image with `view_image` before looking at crops. Judge
   composition, hierarchy, density, safe margins, and whether the reference
   actually supports the intended terminal state.
3. Run the visual-reasoning ladder on the original:

   ```sh
   uv run --with pillow \
     ~/.agents/skills/ui-visual-reasoning/scripts/visual_reasoning_sheet.py \
     .artifacts/design/<image> \
     --goal '<one concrete visual optimization goal>' \
     --out-dir .artifacts/ui-visual-reasoning/<iteration>
   jq '{goal, grid, previewMinEdge,
     image: (.screenshots[0] | {file, contactSheet, blankTileCount,
       previews: [.previews[] | {scale, pixelSize, byteSize, file}],
       tiles: [.tiles[] | {id, blankScore, normalizedBounds}]})}' \
     .artifacts/ui-visual-reasoning/<iteration>/report.json
   ```

4. Inspect the smallest useful preview, the contact sheet, and only the
   selected tile variants. Use `view_image` on the whole reference and the
   selected tiles; do not implement from a thumbnail alone or load every tile
   without a question.
5. Write a short rework brief: evidence, required change, preserve, and
   recheck. Keep generated artifacts under `.artifacts/` or the capsule.

## Implement and prove

1. Convert the brief into one user-visible behavior or state. Prefer a deep
   terminal module and a thin SwiftUI surface. Use `dev-tdd` for deterministic
   behavior: write a failing test, confirm the intended red, implement the
   smallest green change, and run the relevant full suite.
2. Capture the result and repeat the visual pass:

   ```sh
   make test
   make simulator-screenshot
   make visual-reasoning \
     SCREENSHOT=.artifacts/screenshots/commandworkspace-iphone.png \
     GOAL='<same optimization goal>'
   ```

   Compare the complete new screenshot with the reference and prior report.
   Reject changes that hide runtime truth, reduce terminal usefulness, or add
   unexplained empty space.
3. For every meaningful vertical slice, run the private device loop:

   ```sh
   make deploy-iphone
   make deploy-ipad
   ```

   These build, development-sign, install, and launch on the paired devices.
   Unlock the iPad before the launch step. If a device is locked, unavailable,
   or unsigned, preserve the exact boundary rather than reporting success.

## Completion record

Update the active capsule slice and write a new status snapshot with the
decision, changed files, ChatGPT lanes, visual artifacts, tests, deployment
results, and the next meaningful slice. Keep `goal.md` limited to durable
workflow defaults; keep current conversation IDs and device state in status.

## Common failures

- ChatGPT cannot observe the model or tool: refresh auth/capabilities once;
  retry only a structured pre-send failure marked safe; otherwise continue with
  local evidence and record the missing lane.
- Generated image is only a thumbnail: do not implement from it; recover the
  original or mark artifact recovery incomplete.
- Visual reasoning reports blank tiles: treat them as a density question, not
  automatically as a defect; inspect the whole reference and selected tiles.
- Simulator passes but device deploy fails: report build, install, and launch
  separately. A locked physical device is not a product failure, but it is not
  launch evidence.
