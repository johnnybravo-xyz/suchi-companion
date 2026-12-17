import Flutter
import UIKit
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let scanChannel = ScanChannel()
  private static let shareChannel = ShareChannel()
  private static let storageChannel = StorageChannel()
  private let documentChannel = DocumentChannel()
  private let pairingChannel = PairingChannel()
  private static let folderChannel = FolderChannel()
  private let layoutChannel = LayoutChannel()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // The first handler registered wins. Restore other handlers only after
    // setting the repeat delay, which can differ from Dart's initial delay.
    WorkmanagerPlugin.registerPeriodicTask(
      withIdentifier: "page.suchi.companion.folder-watch",
      earliestBeginInSeconds: 900
    )
    WorkmanagerPlugin.registerLaunchHandlers()
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
      if let registrar = registry.registrar(forPlugin: "SuchiBackgroundFiles") {
        let messenger = registrar.messenger()
        AppDelegate.storageChannel.register(binaryMessenger: messenger)
        AppDelegate.shareChannel.register(binaryMessenger: messenger, headless: true)
        AppDelegate.folderChannel.register(binaryMessenger: messenger, headless: true)
      }
    }
    WorkmanagerPlugin.registerBGProcessingTask(withIdentifier: SuchiShareConstants.importTask)
    WorkmanagerPlugin.registerBGProcessingTask(
      withIdentifier: "page.suchi.companion.background-upload.processing"
    )
    // iOS requires a handler for the exact ID before Workmanager submits it.
    WorkmanagerPlugin.registerBGContinuedProcessingTask(
      withIdentifier: "page.suchi.companion.background-upload.continued.queue"
    )
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "SuchiLayoutChannel"
    ) {
      layoutChannel.register(registrar: registrar)
    }
    scanChannel.register(
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    Self.shareChannel.register(
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    Self.storageChannel.register(
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    documentChannel.register(
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    pairingChannel.register(
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    Self.folderChannel.register(
      binaryMessenger: engineBridge.applicationRegistrar.messenger(),
      headless: false
    )
  }
}
