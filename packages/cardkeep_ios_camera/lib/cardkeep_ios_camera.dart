/// iPhone camera tuning for CardKeep's card scanner.
///
/// Works alongside the `camera` plugin: it addresses the same AVCaptureDevice by
/// its unique id (the `camera` plugin's `CameraDescription.name`) after the
/// controller is initialised. iOS only; calls on other platforms throw
/// MissingPluginException, so callers check `Platform.isIOS` first.
library;

import 'package:flutter/services.dart';

/// What the lens can do, read after [IosCardCamera.tuneForCards].
class IosLensInfo {
  /// Closest distance the lens can focus at, in millimetres; null when iOS doesn't say.
  final int? minFocusMm;

  /// Horizontal field of view of the active format (its long side), in degrees.
  final double fieldOfViewDeg;

  /// Active format size in sensor pixels (landscape: width >= height).
  final int formatWidth, formatHeight;

  /// Highest zoom factor the active format allows.
  final double maxZoom;

  /// Zoom factors that crop the sensor at full detail instead of upscaling (iOS 16+), e.g. 2.0.
  final List<double> nativeZoomFactors;

  /// Which tunings were applied (for logs): nearRange, fastFocus, noFaceFocus.
  final List<String> applied;

  /// AVCaptureDevice.DeviceType raw value, e.g. AVCaptureDeviceTypeBuiltInWideAngleCamera.
  final String deviceType;

  const IosLensInfo({
    required this.minFocusMm,
    required this.fieldOfViewDeg,
    required this.formatWidth,
    required this.formatHeight,
    required this.maxZoom,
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
      nativeZoomFactors: [for (final f in (m['nativeZoomFactors'] as List?) ?? const []) (f as num).toDouble()],
      applied: [for (final a in (m['applied'] as List?) ?? const []) a as String],
      deviceType: m['deviceType'] as String? ?? '',
    );
  }

  @override
  String toString() =>
      'IosLensInfo(minFocus ${minFocusMm ?? '?'} mm, fov ${fieldOfViewDeg.toStringAsFixed(1)}°, '
      '${formatWidth}x$formatHeight, maxZoom ${maxZoom.toStringAsFixed(1)}, native $nativeZoomFactors, '
      'applied $applied, $deviceType)';
}

class IosCardCamera {
  IosCardCamera._();

  static const _channel = MethodChannel('cardkeep/ios_camera');

  /// Sets the lens up for a card held in front of it (near-range, fast autofocus,
  /// no face-driven focus) and reports what the lens can do. Call after the camera
  /// controller is initialised and its focus mode set.
  static Future<IosLensInfo> tuneForCards(String deviceId) async {
    final m = await _channel.invokeMapMethod<Object?, Object?>('tuneForCards', {'deviceId': deviceId});
    return IosLensInfo._fromMap(m!);
  }

  /// Waits until the lens has stopped moving (or [timeout]); true when focus settled.
  static Future<bool> waitForFocus(String deviceId, {Duration timeout = const Duration(milliseconds: 700)}) async {
    final settled = await _channel.invokeMethod<bool>('waitForFocus', {
      'deviceId': deviceId,
      'timeoutMs': timeout.inMilliseconds,
    });
    return settled ?? false;
  }
}
