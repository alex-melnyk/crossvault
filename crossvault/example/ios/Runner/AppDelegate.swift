import Flutter
import Security
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // UIScene lifecycle (Info.plist UIApplicationSceneManifest): the engine is
  // created by FlutterSceneDelegate, so plugins are registered here.
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KeychainProbe") {
      KeychainProbe.register(registrar.messenger())
    }
  }
}

/// Test support for integration_test/darwin_keychain_test.dart: reads keychain
/// attributes and writes items directly, the way other code (1.x,
/// flutter_secure_storage, a host app) would. Not part of the plugin.
enum KeychainProbe {
  static func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "crossvault_example/keychain_probe", binaryMessenger: messenger)
    // Keychain calls run off the main thread: on iOS the Dart UI thread is
    // the main thread, so a slow keychain call there would stall the tests
    // and their timeouts.
    channel.setMethodCallHandler { call, reply in
      DispatchQueue.global(qos: .userInitiated).async {
        handle(call) { value in DispatchQueue.main.async { reply(value) } }
      }
    }
  }

  private static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let fileKeychain = args["fileKeychain"] as? Bool ?? false
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: args["service"] as? String ?? "",
      kSecAttrAccount as String: args["account"] as? String ?? "",
    ]
    if !fileKeychain {
      #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
      #endif
    }
    switch call.method {
    case "attributes":
      if !fileKeychain {
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
      }
      query[kSecReturnAttributes as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitAll
      var items: AnyObject?
      let status = SecItemCopyMatching(query as CFDictionary, &items)
      if status == errSecItemNotFound {
        result([])
      } else if status != errSecSuccess {
        result(FlutterError(code: "\(status)", message: "SecItemCopyMatching", details: nil))
      } else {
        let list = (items as? [[String: Any]] ?? []).map { item -> [String: Any] in
          [
            "accessible": item[kSecAttrAccessible as String] as? String ?? "",
            "synchronizable": (item[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue
              ?? false,
          ]
        }
        result(list)
      }
    case "add":
      query[kSecValueData as String] = Data((args["value"] as? String ?? "").utf8)
      if !fileKeychain {
        query[kSecAttrAccessible as String] = (args["accessible"] as? String ?? "ak") as CFString
        query[kSecAttrSynchronizable as String] = args["synchronizable"] as? Bool ?? false
      }
      result(Int(SecItemAdd(query as CFDictionary, nil)))
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
