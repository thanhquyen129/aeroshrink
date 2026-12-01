import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var mediaEngineBridge: MediaEngineBridge?
  private weak var bridgeBinaryMessenger: FlutterBinaryMessenger?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    if let controller = window?.rootViewController as? FlutterViewController {
      let messenger = controller.binaryMessenger
      let bridge = MediaEngineBridge(binaryMessenger: messenger)
      MediaEngineHostApiSetup.setUp(binaryMessenger: messenger, api: bridge)
      bridge.start()
      mediaEngineBridge = bridge
      bridgeBinaryMessenger = messenger
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func applicationWillTerminate(_ application: UIApplication) {
    teardownMediaEngineBridge()
    super.applicationWillTerminate(application)
  }

  deinit {
    teardownMediaEngineBridge()
  }

  private func teardownMediaEngineBridge() {
    mediaEngineBridge?.dispose()
    mediaEngineBridge = nil
    if let messenger = bridgeBinaryMessenger {
      MediaEngineHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
      bridgeBinaryMessenger = nil
    }
  }
}
