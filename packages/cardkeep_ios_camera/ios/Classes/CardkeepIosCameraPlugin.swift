import AVFoundation
import Flutter

/// Camera tuning for card scanning. Works on the same AVCaptureDevice the `camera`
/// plugin opened (devices are shared objects, found by unique id).
public class CardkeepIosCameraPlugin: NSObject, FlutterPlugin {
  private let queue = DispatchQueue(label: "cardkeep.ios_camera", qos: .userInitiated)

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "cardkeep/ios_camera", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(CardkeepIosCameraPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    guard let id = args["deviceId"] as? String, let device = AVCaptureDevice(uniqueID: id) else {
      result(FlutterError(code: "no_device", message: "No camera with that id", details: nil))
      return
    }
    switch call.method {
    case "tuneForCards":
      queue.async {
        let info = Self.tune(device)
        DispatchQueue.main.async { result(info) }
      }
    case "waitForFocus":
      let timeoutMs = args["timeoutMs"] as? Int ?? 700
      queue.async {
        let settled = Self.waitForFocus(device, timeoutMs: timeoutMs)
        DispatchQueue.main.async { result(settled) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func tune(_ d: AVCaptureDevice) -> [String: Any] {
    var applied: [String] = []
    do {
      try d.lockForConfiguration()
      // Search the near range first: a card is 15 to 40 cm away, never across the room.
      if d.isAutoFocusRangeRestrictionSupported {
        d.autoFocusRangeRestriction = .near
        applied.append("nearRange")
      }
      // Smooth focus is for video; it makes the lens slow to arrive.
      if d.isSmoothAutoFocusSupported {
        d.isSmoothAutoFocusEnabled = false
        applied.append("fastFocus")
      }
      // A photo on the card must not pull focus away from the text.
      if #available(iOS 15.4, *) {
        d.automaticallyAdjustsFaceDrivenAutoFocusEnabled = false
        d.isFaceDrivenAutoFocusEnabled = false
        applied.append("noFaceFocus")
      }
      if d.isFocusModeSupported(.continuousAutoFocus) {
        d.focusMode = .continuousAutoFocus
      }
      d.unlockForConfiguration()
    } catch {
      // Another client holds the configuration; report the lens anyway.
    }
    let format = d.activeFormat
    let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
    var native: [Double] = []
    if #available(iOS 16.0, *) {
      native = format.secondaryNativeResolutionZoomFactors.map { Double($0) }
    }
    return [
      "minFocusMm": d.minimumFocusDistance,
      "fieldOfView": Double(format.videoFieldOfView),
      "width": Int(max(dims.width, dims.height)),
      "height": Int(min(dims.width, dims.height)),
      "maxZoom": Double(format.videoMaxZoomFactor),
      "nativeZoomFactors": native,
      "applied": applied,
      "deviceType": d.deviceType.rawValue,
    ]
  }

  /// True once the lens has been still for 80 ms; false if it is still moving at the timeout.
  private static func waitForFocus(_ d: AVCaptureDevice, timeoutMs: Int) -> Bool {
    let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
    var stillSince: Date?
    while Date() < deadline {
      if d.isAdjustingFocus {
        stillSince = nil
      } else {
        let since = stillSince ?? Date()
        stillSince = since
        if Date().timeIntervalSince(since) >= 0.08 { return true }
      }
      Thread.sleep(forTimeInterval: 0.02)
    }
    return !d.isAdjustingFocus
  }
}
