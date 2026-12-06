import AppIntents
import Foundation

/// Where a link from an intent waits until the app's link handler (Runner/AppLinks.swift)
/// is ready; the intent runs inside the app, often before Flutter has started.
enum LinkInbox {
  static var pending: String?
  static var deliver: ((String) -> Void)?

  static func post(_ link: String) {
    if let deliver { deliver(link) } else { pending = link }
  }
}

/// "Scan a card": opens CardKeep on the camera for one card. Used by the Control Center
/// control (also on the Lock Screen and the Action button). It is built into both the app
/// and the widget extension, as iOS requires for a control that opens its app: iOS opens
/// CardKeep and runs perform() there. (Returning a link to open from the extension did
/// nothing on the phone, test 2026-12-06.)
@available(iOS 16.0, *)
struct OpenScannerIntent: AppIntent {
  static let title: LocalizedStringResource = "Scan a card"
  static let description = IntentDescription("Opens CardKeep's camera for one card.")
  static let openAppWhenRun = true

  @MainActor
  func perform() async throws -> some IntentResult {
    LinkInbox.post("cardkeep:///scan?mode=single")
    return .result()
  }
}
