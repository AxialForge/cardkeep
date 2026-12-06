import Flutter
import WidgetKit

/// Hands the widgets what they show (lib/core/platform/home_widgets.dart) through the
/// App Group the app shares with the widget extension: a widget runs in its own process
/// and can't open CardKeep's database. The snapshot stays on the phone.
final class HomeWidgets: NSObject, FlutterPlugin {
  static let group = "group.com.axialforge.cardkeep"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "cardkeep/widgets", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(HomeWidgets(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "followups", let json = call.arguments as? String else {
      return result(FlutterMethodNotImplemented)
    }
    guard let shared = UserDefaults(suiteName: Self.group) else {
      return result(FlutterError(code: "no_app_group", message: "The App Group is missing", details: nil))
    }
    shared.set(json, forKey: "followups")
    WidgetCenter.shared.reloadTimelines(ofKind: "CardKeepFollowUps")
    result(nil)
  }
}
