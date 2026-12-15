import Cocoa
import FlutterMacOS
import Security

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    KeychainProbe.register(flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
    
    // Modern window style without title bar
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.styleMask.insert(.fullSizeContentView)
    
    // Optional: Enable traffic light buttons (close, minimize, maximize)
    self.standardWindowButton(.closeButton)?.isHidden = false
    self.standardWindowButton(.miniaturizeButton)?.isHidden = false
    self.standardWindowButton(.zoomButton)?.isHidden = false
    
    // Set minimum window size
    self.minSize = NSSize(width: 800, height: 600)
    
    // Center window on screen
    self.center()
    
    // Enable window to be resizable
    self.isMovableByWindowBackground = true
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
