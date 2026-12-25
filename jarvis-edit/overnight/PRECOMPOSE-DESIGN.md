# Pre-compose / nested comps — design (not yet implemented)

Why deferred overnight: schema + compositor recursion cannot be
CI-verified while Mister Exotic sleeps (approval card). Implementing
blind risks breaking the verified build. Design is ready to execute
in the morning with CI gates.

## Model
- New LayerKind.comp; JELayer gains `childLayers: [JELayer] = []`
  (recursive Codable; tolerant decodeIfPresent, default []).
- Sanitize: cap nesting depth at 3 (recursive sanitize with depth
  param), cap total layers across tree at 500, dedupe UUIDs tree-wide,
  reject a comp containing itself (IDs are fresh on pre-compose, so
  cycles only possible via corrupt JSON — depth cap covers it).
- Pre-compose action: selected layers move into a new comp layer at
  the front-most selected index; comp start = min start, duration =
  max end - min start; child starts rebased by -comp.start.
  Parenting pointing outside the group is cleared with status message.

## Compositor
- JECompositor instruction snapshot already carries layer list; for a
  comp layer, recursively render childLayers into an image at
  (time - layer.start), then treat as source image for transform/
  effects/masks/matte like other kinds.
- Matte source lookup must not descend into comps (matte layer is a
  sibling, as in AE).
- Solo/enabled semantics: comp enabled gates children; solo inside a
  comp only affects that comp (AE behavior).
- Video tracks: CompositionBuilder must register tracks for video
  layers nested in comps (walk tree when collecting source tracks),
  with time mapping offset by comp start. This is the riskiest part:
  AVComposition track insertion ranges for nested clips.
  Alternative safer v1: render comp children from stills via
  AVAssetImageGenerator per frame — too slow for export.
  Preferred: flatten at build time — expand comp layers into the
  instruction's layer list with composed transform/opacity and time
  offset, only when comp has no effects/mask/matte of its own;
  otherwise fall back to recursive render.

## UI
- Timeline: comp layer bar (purple), double-tap / "Open Comp" button
  pushes a breadcrumb; editing context stack in ProjectStore
  (compPath: [UUID]); panels operate on current comp's layers.
- "Pre-compose" toolbar button (needs multi-select first — currently
  single selection; v1 could pre-compose the selected layer only,
  which still enables nesting/effects grouping).

## Tests
- Unit: childLayers JSON round-trip, depth-cap sanitize, rebase math.
- SelfTest: comp layer with shape+text children renders a change;
  comp with mask/effect applies them to the group.
- CI simulator gate must pass before shipping.

## Estimate
Half day with CI iterations. Do not ship without green gates.

## Cycle 38 refinement
- v1 scope locked: pre-compose selected layer only (no multi-select
  yet); comp layer gets effects/masks/matte/transform as a group.
- Flatten fast path only when comp has no own effects/mask/matte and
  identity-ish transform; recursive render otherwise. Decide by
  SelfTest pixel equality between flattened and recursive renders.
- Migration: old projects decode childLayers=[]; comp kind unknown to
  older builds decodes via tolerant LayerKind fallback (verify).
- Undo: pre-compose is one project mutation = one undo step.
