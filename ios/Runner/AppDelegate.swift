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
