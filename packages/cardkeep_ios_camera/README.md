# cardkeep_ios_camera

iPhone camera tuning for CardKeep's card scanner. iOS only.

Why it exists: on Pro iPhones the main (wide) camera cannot focus closer than about 20 cm. The scanner wants
the card to fill at least half the frame, which with the main lens means holding it 11 to 17 cm away: too
close to focus, so the first iPhone scans came out blurred. CardKeep does what Apple recommends for close-up
scanning (WWDC21 "What's new in camera capture", AVCamBarcode): **zoom in** so the card fills the frame while
the phone is held beyond the closest focus distance. And it uses the **multi-lens back camera** (triple or
dual wide, listed by the patched `camera_avfoundation` in `packages/third_party`), which switches to the ultra
wide by itself when the card is closer than that anyway (macro), as the Camera app does.

What it does, on the AVCaptureDevice the `camera` plugin opened (same unique id):

- `preferredBackCamera`: unique id of the multi-lens back camera (triple, else dual wide), or null.
- `tuneForCards`: automatic lens switching, near-range autofocus restriction, fast (not smooth) autofocus, no
  face-driven focus; returns the main lens's closest focus distance, field of view, format size, max zoom and
  full-detail zoom factors (iOS 16+), all relative to the main lens, plus `zoomBase`: the camera's zoom level
  that shows the main lens (2 on a Pro iPhone's triple camera, whose zoom 1 is the ultra wide). The app turns
  that into a zoom with `cardZoomFor` (`lib/scan/close_focus.dart`).
- `waitForFocus`: waits until the lens has stopped moving (up to a timeout) before the shutter fires.
- `activeLens`: the lens the camera is using now (logged with each shot, to see when it went to macro).
- `shutterPresses`: Camera Control and volume-button presses through `AVCaptureEventInteraction` (iOS 17.2+),
  as in the Camera app; the scanner listens only while its camera is on screen.

Used from `lib/features/scan/scan_screen.dart` when `Platform.isIOS`.
