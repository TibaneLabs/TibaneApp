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
    // Device-only storage: a directory iCloud and Finder/iTunes backups skip,
    // for secrets that must never leave this phone (the device share's
    // password-protected fallback copy).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DeviceOnlyStorage") {
      let channel = FlutterMethodChannel(
        name: "net.tibane.tibaneapp/device_storage", binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { call, result in
        guard call.method == "noBackupDir" else {
          result(FlutterMethodNotImplemented)
          return
        }
        do {
          var dir = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
          ).appendingPathComponent("DeviceOnly", isDirectory: true)
          try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
          )
          // Excluding the directory excludes everything in it. Re-applied on
          // every call: a restore or migration can drop the attribute.
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try dir.setResourceValues(values)
          result(dir.path)
        } catch {
          result(FlutterError(code: "no_backup_dir", message: nil, details: nil))
        }
      }
    }

    // CatCard hardware wallet over USB-C, through its CCID smart-card reader
    // and CryptoTokenKit; see CatCardChannel.swift.
    if let catCardRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "CatCard") {
      CatCardChannel.register(with: catCardRegistrar)
    }
    if let appLockRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppLockPasscode") {
      AppLockPasscodeChannel.register(with: appLockRegistrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RecoveryPrivacy") {
      RecoveryPrivacy.register(with: registrar)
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

/// Covers the app switcher and ongoing recording or mirroring. This does
/// not prevent a single screenshot of an active iOS window.
private final class RecoveryPrivacy: NSObject {
  private let cover = UILabel()
  private var message: String?
  private weak var protectedWindow: UIWindow?

  static func register(with registrar: FlutterPluginRegistrar) {
    let privacy = RecoveryPrivacy()
    let channel = FlutterMethodChannel(
      name: "net.tibane.tibaneapp/recovery_privacy", binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "shield":
        privacy.message = call.arguments as? String
        privacy.updateCover()
        result(nil)
      case "copy":
        guard let value = call.arguments as? String, !value.isEmpty else {
          result(FlutterError(code: "copy_failed", message: nil, details: nil))
          return
        }
        UIPasteboard.general.setItems(
          [["public.utf8-plain-text": value]],
          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
        )
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  override init() {
    super.init()
    cover.backgroundColor = .black
    cover.textColor = .white
    cover.numberOfLines = 0
    cover.textAlignment = .center
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cover.isUserInteractionEnabled = true
    cover.accessibilityViewIsModal = true
    for event in [UIApplication.willResignActiveNotification,
                  UIApplication.didBecomeActiveNotification,
                  UIScreen.capturedDidChangeNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(stateChanged(_:)), name: event, object: nil
      )
    }
  }

  @objc private func stateChanged(_ notification: Notification) {
    updateCover(resigning: notification.name == UIApplication.willResignActiveNotification)
  }

  private func updateCover(resigning: Bool = false) {
    guard let message = message else {
      cover.removeFromSuperview()
      protectedWindow = nil
      return
    }
    let app = UIApplication.shared
    if protectedWindow == nil {
      protectedWindow = app.connectedScenes.compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }.first { $0.isKeyWindow }
    }
    guard let window = protectedWindow,
          resigning || app.applicationState != .active || window.screen.isCaptured
    else {
      cover.removeFromSuperview()
      return
    }
    cover.text = message
    cover.frame = window.bounds
    window.addSubview(cover)
  }
}
