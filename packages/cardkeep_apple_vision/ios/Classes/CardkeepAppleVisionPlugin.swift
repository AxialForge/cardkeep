import Flutter
import UIKit
import Vision

/// Text and QR reading with Apple's Vision framework, on the phone only.
public class CardkeepAppleVisionPlugin: NSObject, FlutterPlugin {
  private let queue = DispatchQueue(label: "cardkeep.apple_vision", qos: .userInitiated)

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "cardkeep/apple_vision", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(CardkeepAppleVisionPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
      result(FlutterError(code: "bad_args", message: "path is required", details: nil))
      return
    }
    queue.async {
      do {
        let image = try Self.uprightImage(path)
        let out: [[String: Any]]
        switch call.method {
        case "recognizeText":
          out = try Self.recognizeText(image, languages: args["languages"] as? [String] ?? ["en-US"])
        case "detectQrCodes":
          out = try Self.detectQrCodes(image)
        default:
          DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
          return
        }
        DispatchQueue.main.async { result(out) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "vision_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  private struct VisionError: LocalizedError {
    let errorDescription: String?
  }

  /// Loads the file and bakes in any EXIF turn, so coordinates are those of the upright picture.
  private static func uprightImage(_ path: String) throws -> CGImage {
    guard let ui = UIImage(contentsOfFile: path) else { throw VisionError(errorDescription: "Cannot open \(path)") }
    if ui.imageOrientation == .up, let cg = ui.cgImage { return cg }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let drawn = UIGraphicsImageRenderer(size: ui.size, format: format).image { _ in
      ui.draw(in: CGRect(origin: .zero, size: ui.size))
    }
    guard let cg = drawn.cgImage else { throw VisionError(errorDescription: "Cannot decode \(path)") }
    return cg
  }

  /// Vision's normalised box (origin bottom left) to image pixels (origin top left).
  private static func pixels(_ box: CGRect, _ w: CGFloat, _ h: CGFloat) -> [String: Double] {
    [
      "left": Double(box.minX * w),
      "top": Double((1 - box.maxY) * h),
      "width": Double(box.width * w),
      "height": Double(box.height * h),
    ]
  }

  private static func recognizeText(_ image: CGImage, languages: [String]) throws -> [[String: Any]] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    // Language correction "fixes" names, emails and part numbers into words; the parser wants raw text.
    request.usesLanguageCorrection = false
    let supported = (try? request.supportedRecognitionLanguages()) ?? []
    let wanted = languages.filter { supported.contains($0) }
    if !wanted.isEmpty { request.recognitionLanguages = wanted }

    try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])

    let w = CGFloat(image.width), h = CGFloat(image.height)
    var lines: [[String: Any]] = []
    for obs in request.results ?? [] {
      guard let best = obs.topCandidates(1).first else { continue }
      let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
      if text.isEmpty { continue }
      // Angle of the line's top edge, in image space (y down), 0 = upright.
      let dx = Double((obs.topRight.x - obs.topLeft.x) * w)
      let dy = Double((obs.topLeft.y - obs.topRight.y) * h)
      var angle = atan2(dy, dx) * 180 / .pi
      if angle < 0 { angle += 360 }
      var line: [String: Any] = pixels(obs.boundingBox, w, h)
      line["text"] = text
      line["confidence"] = Double(best.confidence)
      line["angle"] = angle
      lines.append(line)
    }
    // Top to bottom, then left to right, like a reader would.
    lines.sort {
      let (t0, t1) = ($0["top"] as! Double, $1["top"] as! Double)
      return abs(t0 - t1) > 4 ? t0 < t1 : ($0["left"] as! Double) < ($1["left"] as! Double)
    }
    return lines
  }

  private static func detectQrCodes(_ image: CGImage) throws -> [[String: Any]] {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
    let w = CGFloat(image.width), h = CGFloat(image.height)
    var seen = Set<String>()
    var codes: [[String: Any]] = []
    for obs in request.results ?? [] {
      guard let value = obs.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty, seen.insert(value).inserted else { continue }
      var code: [String: Any] = pixels(obs.boundingBox, w, h)
      code["value"] = value
      codes.append(code)
    }
    return codes
  }
}
