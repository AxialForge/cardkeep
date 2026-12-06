import Flutter
import UIKit

/// Opens CardKeep on a screen from outside the app: the Home Screen and Lock Screen
/// widgets and the Control Center control (cardkeep:// links), and the quick actions
/// on the app icon. Dart asks for the link that launched the app ("takeLink") once it
/// is ready and is sent later ones ("open"); lib/app/app_links.dart decides the screen.
final class AppLinks: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private var channel: FlutterMethodChannel?
  private var pending: String?
  private var dartReady = false

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = AppLinks()
    let channel = FlutterMethodChannel(name: "cardkeep/links", binaryMessenger: registrar.messenger())
    instance.channel = channel
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.addSceneDelegate(instance)
    // The Control Center control's intent (Shared/OpenScannerIntent.swift) runs in the app.
    LinkInbox.deliver = { [weak instance] link in instance?.receive(link) }
    if let link = LinkInbox.pending {
      LinkInbox.pending = nil
      instance.receive(link)
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "takeLink":
      dartReady = true
      result(pending)
      pending = nil
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func receive(_ link: String) {
    NSLog("CardKeep link: %@", link)
    if dartReady, let channel {
      channel.invokeMethod("open", arguments: link)
    } else {
      pending = link
    }
  }

  private static func cardKeepURL(_ contexts: Set<UIOpenURLContext>) -> URL? {
    contexts.first(where: { $0.url.scheme == "cardkeep" })?.url
  }

  // MARK: FlutterSceneLifeCycleDelegate

  @objc(scene:willConnectToSession:options:)
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions?) -> Bool {
    guard let options else { return false }
    if let url = Self.cardKeepURL(options.urlContexts) {
      receive(url.absoluteString)
      return true
    }
    if let link = options.shortcutItem?.userInfo?["link"] as? String {
      receive(link)
      return true
    }
    return false
  }

  @objc(scene:openURLContexts:)
  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) -> Bool {
    guard let url = Self.cardKeepURL(contexts) else { return false }
    receive(url.absoluteString)
    return true
  }

  @objc(windowScene:performActionForShortcutItem:completionHandler:)
  func windowScene(
    _ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) -> Bool {
    guard let link = item.userInfo?["link"] as? String else { return false }
    receive(link)
    completionHandler(true)
    return true
  }
}
