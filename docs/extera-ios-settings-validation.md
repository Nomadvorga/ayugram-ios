# exteraGram settings on iOS: recording criteria

Use iOS navigation, typography and controls. The Android references guide grouping,
content and accents. Record light and dark appearances at normal speed with
`simctl io recordVideo`; use `tools/animation_sheet.py` and original `ffprobe`
timestamps. Report frame numbers and times for jumps, gaps and clipping.

## Simulator manager preview

In `smoke/manager.mp4`, the light list scrolls up 400 pt and rests. Its title,
compatibility label and controls in a row should travel together (track textured
regions within a single row), with no blank rows or duplicated labels. The
navigation bar stays anchored. The switch to dark appearance occurs at rest,
without a flash back to light. The list then returns to its initial rows and
offset. Each animated scroll should settle within its one-second capture window
without overshoot. Compare against the probe's visible counts and ±2 pt offset
checks. The QR card has [separate criteria](plugins-qr-sheet-validation.md).

## Account settings on an authenticated simulator

Record opening and closing the overview, Media, chat and energy settings. The
navigation title, back and search controls should follow the standard iOS push
and pop; there should be no second floating toolbar. Check large Dynamic Type,
narrow width and RTL: long values wrap below titles, away from disclosure arrows.
Photo previews should retain their aspect ratio and crop within their masks.

Record row taps, direct switch taps, slider drags, release and cancellation.
The switch moves once per activation, with no reverse flicker on model refresh.
Thumb position and displayed value change together throughout a drag. Release
keeps the selected value across reopening; cancelling the energy drag restores
the prior value. Check accessibility adjustments separately. The unauthenticated
manager recording does not cover these screens.
