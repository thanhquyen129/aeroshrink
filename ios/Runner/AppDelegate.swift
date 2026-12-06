import Darwin
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var mediaEngineBridge: MediaEngineBridge?
  private var batchQueueBridge: BatchQueueBridge?
  private var mediaScannerBridge: MediaScannerBridge?
  private var billingBridge: BillingBridge?
  private weak var bridgeBinaryMessenger: FlutterBinaryMessenger?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // Register BGProcessingTask ("com.tbapp.aeroshrink.overnight") BEFORE returning true
    let container = AeroShrinkEngineContainer.shared
    container.lifetimeUnlock.setProvider {
      LifetimeEntitlementStore.shared.isLifetimeUnlocked()
    }
    container.overnightTaskManager.registerBackgroundTask()

    if let url = launchOptions?[.url] as? URL {
      _ = handleShareHandoffURL(url)
    }

    if let controller = window?.rootViewController as? FlutterViewController {
      let messenger = controller.binaryMessenger

      let mediaBridge = MediaEngineBridge(binaryMessenger: messenger, container: container)
      MediaEngineHostApiSetup.setUp(binaryMessenger: messenger, api: mediaBridge)
      mediaBridge.start()
      mediaEngineBridge = mediaBridge

      let queueBridge = BatchQueueBridge(binaryMessenger: messenger, container: container)
      BatchQueueHostApiSetup.setUp(binaryMessenger: messenger, api: queueBridge)
      queueBridge.start()
      batchQueueBridge = queueBridge

      let scannerBridge = MediaScannerBridge(
        binaryMessenger: messenger,
        textureRegistry: controller,
        presenter: controller,
        container: container
      )
      MediaScannerHostApiSetup.setUp(binaryMessenger: messenger, api: scannerBridge)
      mediaScannerBridge = scannerBridge

      let billing = BillingBridge()
      BillingHostApiSetup.setUp(binaryMessenger: messenger, api: billing)
      billingBridge = billing

      let localeChannel = FlutterMethodChannel(
        name: "com.tbapp.aeroshrink/locale",
        binaryMessenger: messenger
      )
      localeChannel.setMethodCallHandler { call, result in
        let defaults = UserDefaults(suiteName: "group.com.tbapp.aeroshrink")
        switch call.method {
        case "getSavedLocale":
          result(defaults?.string(forKey: "app_locale_override") ?? "system")
        case "setSavedLocale":
          let value = call.arguments as? String ?? "system"
          defaults?.set(value, forKey: "app_locale_override")
          result(nil)
        case "getRadarViewMode":
          let saved = defaults?.string(forKey: "radar_view_mode") ?? "list"
          result(saved == "thumb" ? "thumb" : "list")
        case "setRadarViewMode":
          let value = call.arguments as? String ?? "list"
          defaults?.set(value == "thumb" ? "thumb" : "list", forKey: "radar_view_mode")
          result(nil)
        case "getThemeOverride":
          let mode = defaults?.string(forKey: "theme_override") ?? ""
          if mode != "light" && mode != "dark" {
            result(nil)
          } else {
            let expires = defaults?.object(forKey: "theme_override_expires_at_ms") as? NSNumber
            result([
              "mode": mode,
              "expiresAtMs": expires?.int64Value ?? 0,
            ])
          }
        case "setThemeOverride":
          if let args = call.arguments as? [String: Any],
             let mode = args["mode"] as? String,
             mode == "light" || mode == "dark",
             let expires = args["expiresAtMs"] as? NSNumber {
            defaults?.set(mode, forKey: "theme_override")
            defaults?.set(expires.int64Value, forKey: "theme_override_expires_at_ms")
          } else {
            defaults?.removeObject(forKey: "theme_override")
            defaults?.removeObject(forKey: "theme_override_expires_at_ms")
          }
          result(nil)
        case "getDeviceSummary":
          let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
          let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
          var systemInfo = utsname()
          uname(&systemInfo)
          let model = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingUTF8: $0) ?? "unknown" }
          }
          result([
            "version": "\(version)+\(build)",
            "os": "iOS \(UIDevice.current.systemVersion)",
            "model": model,
          ])
        case "openMailto":
          guard let args = call.arguments as? [String: Any],
                let recipient = args["recipient"] as? String,
                !recipient.isEmpty else {
            result(false)
            return
          }
          let subject = args["subject"] as? String ?? ""
          let body = args["body"] as? String ?? ""
          var components = URLComponents()
          components.scheme = "mailto"
          components.path = recipient
          components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body),
          ]
          guard let url = components.url else {
            result(false)
            return
          }
          UIApplication.shared.open(url, options: [:]) { success in
            result(success)
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }

      bridgeBinaryMessenger = messenger
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if handleShareHandoffURL(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  private func handleShareHandoffURL(_ url: URL) -> Bool {
    guard url.scheme == AeroShrinkAppGroup.urlScheme,
          url.host == "share-handoff",
          let token = url.pathComponents.last,
          !token.isEmpty,
          token != "/" else {
      return false
    }
    DispatchQueue.main.async { [weak self] in
      guard let self = self,
            let root = self.window?.rootViewController else { return }
      let overlay = ShareHandoffOverlayViewController(token: token)
      var presenter = root
      while let presented = presenter.presentedViewController {
        presenter = presented
      }
      presenter.present(overlay, animated: true)
    }
    return true
  }

  override func applicationWillTerminate(_ application: UIApplication) {
    teardownBridges()
    super.applicationWillTerminate(application)
  }

  private func teardownBridges() {
    mediaScannerBridge?.dispose()
    mediaScannerBridge = nil

    batchQueueBridge?.dispose()
    batchQueueBridge = nil

    mediaEngineBridge?.dispose()
    mediaEngineBridge = nil

    billingBridge?.stop()
    billingBridge = nil

    if let messenger = bridgeBinaryMessenger {
      MediaScannerHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
      BatchQueueHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
      MediaEngineHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
      BillingHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
      bridgeBinaryMessenger = nil
    }
  }
}
