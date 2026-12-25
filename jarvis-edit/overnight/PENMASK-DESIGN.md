# Pen / freeform mask — status
Implemented cycle 37 (safe slice, staged, awaiting CI):
- Model: MaskPoint + JEMask.points, tolerant decode, sanitize cap 64,
  clamp -0.5...1.5, shape "pen" allowlisted.
- Rasterize: UIBezierPath polygon through existing feather/expansion/
  invert/opacity pipeline + polygon cache; <3 points rect fallback.
- UI: Pen in mask shape menus (main + extra), seeds pentagon points.
- Tests: points round-trip, sanitize cap/clamp; SelfTest pen render +
  under-3 fallback.
Remaining after green CI:
- Tap in Composition panel to add/drag points while mask editing is
  armed; Done/Clear; minimum 3 points to apply; point handles overlay.
- Roto brush remains out of scope (needs segmentation model).
