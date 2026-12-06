import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Follow-up reminders (flutter_local_notifications): show while CardKeep is open and
    // report taps, which open the contact.
    UNUserNotificationCenter.current().delegate = self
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
    if let cloud = engineBridge.pluginRegistry.registrar(forPlugin: "CardKeepCloudSync") {
      CloudSync.register(with: cloud)
    }
  }
}
