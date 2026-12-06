import Flutter
import ImageIO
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
    guard let args = call.arguments as? [String: Any] else {
      result(FlutterError(code: "bad_args", message: "arguments are required", details: nil))
      return
    }
    if call.method == "detectCard" {
      detectCard(args, result: result)
      return
    }
    if call.method == "detectCardInPhoto" {
      detectCardInPhoto(args, result: result)
      return
    }
    guard let path = args["path"] as? String else {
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

  // ------------------------------------------------------------ live card

  /// Frames for the live outline run on their own queue, and only one at a
  /// time: a frame that arrives while one is in Vision is answered empty, so a
  /// slow frame never builds a queue behind the preview.
  private let liveQueue = DispatchQueue(label: "cardkeep.apple_vision.live", qos: .userInteractive)
  private var liveBusy = false
  private lazy var documentRequest = VNDetectDocumentSegmentationRequest()
  private lazy var rectangleRequest = Self.rectangles()

  private func detectCard(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = args["bytes"] as? FlutterStandardTypedData,
          let w = args["width"] as? Int, let h = args["height"] as? Int, w > 0, h > 0,
          data.data.count >= w * h else {
      result(FlutterError(code: "bad_args", message: "bytes, width and height are required", details: nil))
      return
    }
    if liveBusy {
      result(["busy": true])
      return
    }
    liveBusy = true
    let bytes = data.data
    liveQueue.async { [self] in
      let start = DispatchTime.now()
      var out: [String: Any] = ["candidates": []]
      if let image = Self.grayImage(bytes, w, h) {
        out = Self.findCard(image, w, h, document: documentRequest, rectangles: rectangleRequest)
      }
      out["ms"] = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
      DispatchQueue.main.async {
        self.liveBusy = false
        result(out)
      }
    }
  }

  /// The card in a photo (JPEG or HEIC bytes): decoded small and upright (EXIF applied) for
  /// speed, then the same search as live frames. Corners are normalised (0..1, origin top left)
  /// so they apply to the photo at any size.
  private func detectCardInPhoto(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = args["bytes"] as? FlutterStandardTypedData else {
      result(FlutterError(code: "bad_args", message: "bytes are required", details: nil))
      return
    }
    let bytes = data.data
    queue.async { [self] in
      let start = DispatchTime.now()
      var out: [String: Any] = ["candidates": []]
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 1600,
      ]
      if let source = CGImageSourceCreateWithData(bytes as CFData, nil),
         let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
        let found = Self.findCard(image, image.width, image.height,
                                  document: VNDetectDocumentSegmentationRequest(), rectangles: Self.rectangles())
        let W = Double(image.width), H = Double(image.height)
        out["candidates"] = (found["candidates"] as? [[String: Any]] ?? []).map { c -> [String: Any] in
          var n = c
          let px = c["corners"] as? [Double] ?? []
          n["corners"] = px.enumerated().map { $0.offset % 2 == 0 ? $0.element / W : $0.element / H }
          return n
        }
        out["width"] = image.width
        out["height"] = image.height
      }
      out["ms"] = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
      DispatchQueue.main.async { result(out) }
    }
  }

  /// An upright greyscale preview frame as an image Vision reads.
  private static func grayImage(_ bytes: Data, _ w: Int, _ h: Int) -> CGImage? {
    guard let provider = CGDataProvider(data: bytes.prefix(w * h) as CFData) else { return nil }
    return CGImage(
      width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  /// The card's outline: Vision's document segmentation first (a learned
  /// model: it finds the whole card through a blurry frame, a finger or a busy
  /// table), then its rectangle detector. Corners are image pixels, origin top
  /// left; the caller checks which candidate is shaped like a card.
  private static func findCard(_ image: CGImage, _ w: Int, _ h: Int,
                               document: VNDetectDocumentSegmentationRequest,
                               rectangles: VNDetectRectanglesRequest) -> [String: Any] {
    let W = CGFloat(w), H = CGFloat(h)
    func corners(_ o: VNRectangleObservation) -> [Double] {
      [o.topLeft, o.topRight, o.bottomRight, o.bottomLeft].flatMap { [Double($0.x * W), Double((1 - $0.y) * H)] }
    }
    let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
    var candidates: [[String: Any]] = []
    if (try? handler.perform([document])) != nil {
      for o in document.results ?? [] {
        candidates.append(["corners": corners(o), "confidence": Double(o.confidence), "source": "document"])
      }
    }
    if (try? handler.perform([rectangles])) != nil {
      for o in rectangles.results ?? [] {
        candidates.append(["corners": corners(o), "confidence": Double(o.confidence), "source": "rectangle"])
      }
    }
    return ["candidates": candidates]
  }

  static func rectangles() -> VNDetectRectanglesRequest {
    let r = VNDetectRectanglesRequest()
    r.minimumAspectRatio = 0.3 // cards are 0.55 to 0.64, either way up
    r.maximumAspectRatio = 1.0
    r.minimumSize = 0.15
    r.maximumObservations = 4
    r.quadratureTolerance = 20
    r.minimumConfidence = 0.5
    return r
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
