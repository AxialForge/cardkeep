# cardkeep_ios_camera

iPhone camera tuning for CardKeep's card scanner. iOS only.

Why it exists: on Pro iPhones the main (wide) camera cannot focus closer than about 20 cm. The scanner wants
the card to fill at least half the frame, which with the main lens means holding it 11 to 17 cm away: too
close to focus, so the first iPhone scans came out blurred. The `camera` plugin only offers single physical
lenses (no virtual device with automatic macro switching), so CardKeep does what Apple recommends for
close-up scanning (WWDC21 "What's new in camera capture", AVCamBarcode): **zoom in** so the card fills the
frame while the phone is held beyond the closest focus distance.

What it does, on the AVCaptureDevice the `camera` plugin opened (same unique id):

- `tuneForCards`: near-range autofocus restriction, fast (not smooth) autofocus, no face-driven focus;
  returns the lens's closest focus distance, field of view, format size, max zoom and full-detail zoom
  factors (iOS 16+). The app turns that into a zoom with `cardZoomFor` (`lib/scan/close_focus.dart`).
- `waitForFocus`: waits until the lens has stopped moving (up to a timeout) before the shutter fires.

Used from `lib/features/scan/scan_screen.dart` when `Platform.isIOS`.
