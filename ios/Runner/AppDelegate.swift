import Flutter
import StoreKit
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
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TibaneAppInfo") {
      let channel = FlutterMethodChannel(
        name: "net.tibane.tibaneapp/app_info", binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { call, result in
        if call.method == "version" {
          result(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BackupFileSaver") {
      BackupFileSaver.register(with: registrar)
    }

    // CatCard hardware wallet over USB-C, through its CCID smart-card reader
    // and CryptoTokenKit; see CatCardChannel.swift.
    if let catCardRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "CatCard") {
      CatCardChannel.register(with: catCardRegistrar)
    }
    if let appLockRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppLockPasscode") {
      AppLockPasscodeChannel.register(with: appLockRegistrar)
    }

    // Expose the user's App Store storefront country to Dart via a
    // narrow MethodChannel — avoids pulling in the full
    // in_app_purchase package just to read SKStorefront. The returned
    // value is an ISO 3166-1 alpha-3 code (e.g. "GBR", "USA") and is
    // what Apple expects regional compliance gates to key on. Returns
    // nil when the device is signed out of the App Store or StoreKit
    // hasn't populated storefront yet.
    let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TibaneStorefront")
    let channel = FlutterMethodChannel(
      name: "net.tibane.tibaneapp/storefront",
      binaryMessenger: registrar!.messenger()
    )
    channel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "countryCode":
        if let storefront = SKPaymentQueue.default().storefront {
          result(storefront.countryCode)
        } else {
          result(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

private final class BackupFileSaver: NSObject, UIDocumentPickerDelegate {
  private var pending: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    let saver = BackupFileSaver()
    let channel = FlutterMethodChannel(
      name: "net.tibane.tibaneapp/backup_file", binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "save" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            FileManager.default.fileExists(atPath: path) else {
        result(FlutterError(code: "backup_file_missing", message: nil, details: nil))
        return
      }
      saver.save(path, result: result)
    }
  }

  private func save(_ path: String, result: @escaping FlutterResult) {
    let root = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
      .compactMap { $0.windows.first(where: { $0.isKeyWindow })?.rootViewController }
      .first
    guard pending == nil, var presenter = root else {
      result(FlutterError(code: "backup_picker_unavailable", message: nil, details: nil))
      return
    }
    while let presented = presenter.presentedViewController {
      presenter = presented
    }
    pending = result
    let picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
    picker.delegate = self
    presenter.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    complete(!urls.isEmpty)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    complete(false)
  }

  private func complete(_ saved: Bool) {
    let result = pending
    pending = nil
    result?(saved)
  }
}
