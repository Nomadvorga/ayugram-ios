# QR sheet recording

The simulator smoke records the production QR sheet in `qr-sheet.mp4`. The
`qr-sheet.json` report identifies four scenarios in order: light with explanatory
text and two buttons, light with the code and one button, then the same two
configurations in dark appearance. This uses a synthetic link and a separate
window on the disposable CI simulator.

Before evaluating the recording, the expected frames are:

- Opening: the entire card rises from below the bottom edge while the background
  dims, over the UIKit presentation transition (roughly 0.35 seconds). Its title,
  code, explanatory text and buttons move together without overshoot.
- At rest: the code is square, crisp, centred, 220 points wide and fully visible.
  Its white margin remains visible in both appearances. The card meets the bottom
  edge; the title, text and button labels stay inside it.
- Closing: the entire card leaves downwards and the dimming fades over 0.22
  seconds with an ease-in curve. There is no overshoot or content left behind.
- No frame should show a missing code, clipped code edge, gap below the card,
  duplicated content, independent movement of a button or code, or colour flash
  during a transition. Changing appearance happens between scenarios.

Use `tools/animation_sheet.py` on the original variable-rate recording. Its frame
times must come from `ffprobe`. Inspect the labelled sheets, the motion plot and
every flagged frame; crop the card and track the code and button text when
checking whether they move together. Cite frame indices and timestamps when
reporting acceptance or a defect. A successful smoke report validates the raster
and resting bounds only; the recording still needs frame-by-frame evaluation.

The probe captures UIKit's coordinator duration in the sheet's first
`viewWillAppear`, when UIKit has attached the presentation coordinator, and reads
that captured value after presentation completes. A missing duration, a duration
other than 0.35 seconds, or invalid QR layout produces a distinct fixed error code
in the simulator report. The reported duration describes the transition contract;
rendered timing and motion still come from the recording's frames.
