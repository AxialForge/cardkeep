import AVFoundation
import AVKit
import Flutter
import UIKit

/// Camera tuning for card scanning. Works on the same AVCaptureDevice the `camera`
/// plugin opened (devices are shared objects, found by unique id), and picks the
/// multi-lens back camera for it (the patched `camera_avfoundation` lists it).
public class CardkeepIosCameraPlugin: NSObject, FlutterPlugin {
  private let queue = DispatchQueue(label: "cardkeep.ios_camera", qos: .userInitiated)

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "cardkeep/ios_camera", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(CardkeepIosCameraPlugin(), channel: channel)
    FlutterEventChannel(name: "cardkeep/ios_camera/shutter", binaryMessenger: registrar.messenger())
      .setStreamHandler(ShutterButtons())
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    if call.method == "preferredBackCamera" {
      result(Self.preferredBackCamera())
      return
    }
    if call.method == "setStreamLongEdge" {
      // Read by the patched camera_avfoundation for every preview frame it sends.
      UserDefaults.standard.set(args["longEdge"] as? Int ?? 0, forKey: "CardKeepStreamLongEdge")
      result(nil)
      return
    }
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
    case "activeLens":
      // The lens a multi-lens camera is using right now (ultra wide = macro when zoomed in).
      result((device.activePrimaryConstituent ?? device).deviceType.rawValue)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// The back camera that switches lenses by itself (a virtual device: triple, or dual wide), as
  /// the Camera app uses: it moves to the ultra wide when the card is closer than the main lens can
  /// focus (macro). Nil when the phone has none; the caller keeps the plain main lens.
  private static func preferredBackCamera() -> String? {
    let found = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera], mediaType: .video, position: .back
    ).devices
    let best = found.first { $0.deviceType == .builtInTripleCamera } ?? found.first
    return best?.uniqueID
  }

  private static func tune(_ d: AVCaptureDevice) -> [String: Any] {
    var applied: [String] = []
    do {
      try d.lockForConfiguration()
      // A multi-lens camera picks the lens itself: by zoom, and to the ultra wide when the
      // subject is too close for the main lens (macro). That is the default; make sure of it.
      if d.isVirtualDevice {
        d.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
        applied.append("autoLens")
      }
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
    // On a multi-lens camera zoom 1 is the widest lens. Everything is reported for the main
    // (wide) lens, which takes over at the first switch-over zoom (`zoomBase`, 2 on a Pro
    // iPhone): its focus range, its field of view and zoom factors relative to it.
    var zoomBase = 1.0
    var main = d
    var switchOver: [Double] = []
    if d.isVirtualDevice {
      switchOver = d.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
      let lenses = d.constituentDevices
      if lenses.contains(where: { $0.deviceType == .builtInUltraWideCamera }), let first = switchOver.first, first > 1 {
        zoomBase = first
      }
      if let wide = lenses.first(where: { $0.deviceType == .builtInWideAngleCamera }) { main = wide }
    }
    let fovAll = Double(format.videoFieldOfView)
    let fovMain = 2 * atan(tan(fovAll * .pi / 360) / zoomBase) * 180 / .pi
    var nativeRaw: [Double] = []
    if #available(iOS 16.0, *) {
      nativeRaw = format.secondaryNativeResolutionZoomFactors.map { Double($0) }
    }
    return [
      "minFocusMm": main.minimumFocusDistance,
      "fieldOfView": fovMain,
      "width": Int(max(dims.width, dims.height)),
      "height": Int(min(dims.width, dims.height)),
      "maxZoom": Double(format.videoMaxZoomFactor) / zoomBase,
      "nativeZoomFactors": nativeRaw.map { $0 / zoomBase }.filter { $0 > 1.01 },
      "zoomBase": zoomBase,
      "applied": applied,
      "deviceType": d.deviceType.rawValue,
      // For logs: what the camera itself reports.
      "deviceMinFocusMm": d.minimumFocusDistance,
      "switchOver": switchOver,
      "nativeRaw": nativeRaw,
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

/// The phone's own shutter buttons while the scanner listens: Camera Control (iPhone 16 and
/// later) and the volume buttons, through Apple's AVCaptureEventInteraction (iOS 17.2+), as in
/// the Camera app. A press is sent when the button is released. While nobody listens the
/// buttons do what they normally do. iOS delivers the presses only while a capture session runs.
final class ShutterButtons: NSObject, FlutterStreamHandler {
  private var sink: FlutterEventSink?
  private var interaction: UIInteraction?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    guard #available(iOS 17.2, *) else { return nil }
    let press: (AVCaptureEvent) -> Void = { [weak self] event in
      if event.phase == .ended { self?.sink?("press") }
    }
    let i = AVCaptureEventInteraction(primary: press, secondary: press)
    guard let view = Self.hostView() else {
      return FlutterError(code: "no_view", message: "No window to listen in", details: nil)
    }
    view.addInteraction(i)
    interaction = i
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    if let i = interaction { i.view?.removeInteraction(i) }
    interaction = nil
    sink = nil
    return nil
  }

  private static func hostView() -> UIView? {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    return (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController?.view
  }
}
