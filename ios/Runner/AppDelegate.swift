import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let links = engineBridge.pluginRegistry.registrar(forPlugin: "CardKeepAppLinks") {
      AppLinks.register(with: links)
    }
    if let widgets = engineBridge.pluginRegistry.registrar(forPlugin: "CardKeepHomeWidgets") {
      HomeWidgets.register(with: widgets)
    }
  }
}
