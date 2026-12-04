import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var mediaEngineBridge: MediaEngineBridge?
  private var batchQueueBridge: BatchQueueBridge?
  private var mediaScannerBridge: MediaScannerBridge?
  private weak var bridgeBinaryMessenger: FlutterBinaryMessenger?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // Register BGProcessingTask ("com.tbapp.aeroshrink.overnight") BEFORE returning true
    let container = AeroShrinkEngineContainer.shared
    container.overnightTaskManager.registerBackgroundTask()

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
        textureRegistry: controller.engine.textureRegistry,
        presenter: controller,
        container: container
      )
      MediaScannerHostApiSetup.setUp(binaryMessenger: messenger, api: scannerBridge)
      mediaScannerBridge = scannerBridge

      bridgeBinaryMessenger = messenger
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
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

    if let messenger = bridgeBinaryMessenger {
      MediaScannerHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
      BatchQueueHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
      MediaEngineHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
      bridgeBinaryMessenger = nil
    }
  }
}
