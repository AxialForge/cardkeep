/// iPhone camera tuning for CardKeep's card scanner.
///
/// Works alongside the `camera` plugin: it addresses the same AVCaptureDevice by
/// its unique id (the `camera` plugin's `CameraDescription.name`) after the
/// controller is initialised. iOS only; calls on other platforms throw
/// MissingPluginException, so callers check `Platform.isIOS` first.
library;

import 'package:flutter/services.dart';

/// What the lens can do, read after [IosCardCamera.tuneForCards].
///
/// On a multi-lens camera (triple, dual wide) everything is for the main lens:
/// zoom 1 there is the ultra wide, and the main lens takes over at [zoomBase].
/// Zoom factors here are relative to the main lens; multiply by [zoomBase] for
/// the camera's own zoom level.
class IosLensInfo {
  /// Closest distance the main lens can focus at, in millimetres; null when iOS doesn't say.
  final int? minFocusMm;

  /// Horizontal field of view of the main lens in the active format (its long side), in degrees.
  final double fieldOfViewDeg;

  /// Active format size in sensor pixels (landscape: width >= height).
  final int formatWidth, formatHeight;

  /// Highest zoom factor the active format allows (relative to the main lens).
  final double maxZoom;

  /// The camera's zoom level that shows the main lens: 1 for a single lens,
  /// the first switch-over factor (2 on Pro iPhones) for a multi-lens camera.
  final double zoomBase;

  /// Zoom factors that crop the sensor at full detail instead of upscaling (iOS 16+), e.g. 2.0.
  final List<double> nativeZoomFactors;

  /// Which tunings were applied (for logs): autoLens, nearRange, fastFocus, noFaceFocus.
  final List<String> applied;

  /// AVCaptureDevice.DeviceType raw value, e.g. AVCaptureDeviceTypeBuiltInWideAngleCamera.
  final String deviceType;

  const IosLensInfo({
    required this.minFocusMm,
    required this.fieldOfViewDeg,
    required this.formatWidth,
    required this.formatHeight,
    required this.maxZoom,
    this.zoomBase = 1,
    required this.nativeZoomFactors,
    required this.applied,
    required this.deviceType,
  });

  factory IosLensInfo._fromMap(Map<Object?, Object?> m) {
    final minFocus = (m['minFocusMm'] as num).toInt();
    return IosLensInfo(
      minFocusMm: minFocus > 0 ? minFocus : null,
      fieldOfViewDeg: (m['fieldOfView'] as num).toDouble(),
      formatWidth: (m['width'] as num).toInt(),
      formatHeight: (m['height'] as num).toInt(),
      maxZoom: (m['maxZoom'] as num).toDouble(),
      zoomBase: (m['zoomBase'] as num?)?.toDouble() ?? 1,
      nativeZoomFactors: [for (final f in (m['nativeZoomFactors'] as List?) ?? const []) (f as num).toDouble()],
      applied: [for (final a in (m['applied'] as List?) ?? const []) a as String],
      deviceType: m['deviceType'] as String? ?? '',
    );
  }

  @override
  String toString() =>
      'IosLensInfo(minFocus ${minFocusMm ?? '?'} mm, fov ${fieldOfViewDeg.toStringAsFixed(1)}°, '
      '${formatWidth}x$formatHeight, maxZoom ${maxZoom.toStringAsFixed(1)}, zoomBase $zoomBase, native $nativeZoomFactors, '
      'applied $applied, $deviceType)';
}

class IosCardCamera {
  IosCardCamera._();

  static const _channel = MethodChannel('cardkeep/ios_camera');
  static const _shutter = EventChannel('cardkeep/ios_camera/shutter');

  /// Presses of the phone's shutter buttons (Camera Control, volume up or
  /// down), one event per press, while listened to (iOS 17.2+; nothing on
  /// older iOS). Listening takes the buttons over: volume doesn't change. Cancel
  /// the subscription whenever the camera is not on screen.
  static Stream<void> shutterPresses() => _shutter.receiveBroadcastStream().map((_) {});

  /// Unique id (`CameraDescription.name`) of the multi-lens back camera, which
  /// switches to the ultra wide by itself when a card is closer than the main
  /// lens can focus (macro). Null when the phone has only single lenses.
  static Future<String?> preferredBackCamera() => _channel.invokeMethod<String>('preferredBackCamera');

  /// Preview frames sent to Dart are scaled down to this long edge (0 = full
  /// size) by the patched camera plugin. Full size (12 MP) made the live
  /// outline lag; Sweep cuts cards out of the frames and keeps more detail.
  static Future<void> setStreamLongEdge(int longEdge) =>
      _channel.invokeMethod<void>('setStreamLongEdge', {'longEdge': longEdge});

  /// Sets the lens up for a card held in front of it (near-range, fast autofocus,
  /// no face-driven focus) and reports what the lens can do. Call after the camera
  /// controller is initialised and its focus mode set.
  static Future<IosLensInfo> tuneForCards(String deviceId) async {
    final m = await _channel.invokeMapMethod<Object?, Object?>('tuneForCards', {'deviceId': deviceId});
    return IosLensInfo._fromMap(m!);
  }

  /// AVCaptureDevice.DeviceType raw value of the lens in use: on a multi-lens
  /// camera the one it switched to (the ultra wide when it went to macro).
  static Future<String?> activeLens(String deviceId) =>
      _channel.invokeMethod<String>('activeLens', {'deviceId': deviceId});

  /// Waits until the lens has stopped moving (or [timeout]); true when focus settled.
  static Future<bool> waitForFocus(String deviceId, {Duration timeout = const Duration(milliseconds: 700)}) async {
    final settled = await _channel.invokeMethod<bool>('waitForFocus', {
      'deviceId': deviceId,
      'timeoutMs': timeout.inMilliseconds,
    });
    return settled ?? false;
  }
}
