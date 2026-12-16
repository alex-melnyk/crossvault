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
    switch call.method {
    case "attributes":
      if fileKeychain {
        // Only the file keychain: an explicit false, and no item that a
        // data-protection lookup also returns.
        query[kSecUseDataProtectionKeychain as String] = false
      } else {
        query[kSecUseDataProtectionKeychain as String] = true
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
      }
      query[kSecReturnAttributes as String] = true
      query[kSecReturnPersistentRef as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitAll
      var items: AnyObject?
      let status = SecItemCopyMatching(query as CFDictionary, &items)
      if status == errSecItemNotFound {
        result([])
      } else if status != errSecSuccess {
        result(FlutterError(code: "\(status)", message: "SecItemCopyMatching", details: nil))
      } else {
        var found = items as? [[String: Any]] ?? []
        if fileKeychain {
          let dataProtection = dataProtectionRefs(query)
          found = found.filter { item in
            guard let ref = item[kSecValuePersistentRef as String] as? Data else { return true }
            return !dataProtection.contains(ref)
          }
        }
        let list = found.map { item -> [String: Any] in
          [
            "accessible": item[kSecAttrAccessible as String] as? String ?? "",
            "synchronizable": (item[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue
              ?? false,
          ]
        }
        result(list)
      }
    case "add":
      // File keychain: the way crossvault 1.x and flutter_secure_storage
      // wrote on macOS, without kSecUseDataProtectionKeychain.
      if !fileKeychain {
        query[kSecUseDataProtectionKeychain as String] = true
        query[kSecAttrSynchronizable as String] = args["synchronizable"] as? Bool ?? false
      }
      query[kSecAttrAccessible as String] = (args["accessible"] as? String ?? "ak") as CFString
      query[kSecValueData as String] = Data((args["value"] as? String ?? "").utf8)
      result(Int(SecItemAdd(query as CFDictionary, nil)))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Persistent references of the data-protection items with the service
  /// and account of `query`; empty when the build cannot use that keychain.
  private static func dataProtectionRefs(_ query: [String: Any]) -> Set<Data> {
    var q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: query[kSecAttrService as String] ?? "",
      kSecAttrAccount as String: query[kSecAttrAccount as String] ?? "",
      kSecUseDataProtectionKeychain as String: true,
      kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
    ]
    q[kSecReturnPersistentRef as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitAll
    var refs: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &refs) == errSecSuccess else { return [] }
    return Set(refs as? [Data] ?? [])
  }
}
