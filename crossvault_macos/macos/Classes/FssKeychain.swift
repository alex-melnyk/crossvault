// Reads flutter_secure_storage's Keychain items for
// Crossvault.importFromFlutterSecureStorage.
//
// This file is identical in
//   crossvault_ios/ios/Classes/FssKeychain.swift
//   crossvault_macos/macos/Classes/FssKeychain.swift
// Edit both together; a unit test in crossvault_macos checks that they match.
//
// The format is described in crossvault/FLUTTER_SECURE_STORAGE_FORMATS.md:
// generic passwords with kSecAttrService = accountName, kSecAttrAccount =
// the key and the UTF-8 value as data.

#if os(iOS)
  import Flutter
#elseif os(macOS)
  import FlutterMacOS
#endif
import Foundation
import LocalAuthentication
import Security

/// The `fssReadAll` and `fssDelete` methods. Must match
/// `FlutterSecureStorageChannel` in crossvault_platform_interface.
enum FssKeychain {
  static let readAll = "fssReadAll"
  static let delete = "fssDelete"

  static let argAccountName = "fssAccountName"
  static let argGroupId = "fssGroupId"
  static let argKeys = "fssKeys"

  static let resultValues = "values"
  static let resultFailures = "failures"
  static let failureCode = "code"
  static let failureMessage = "message"

  static let defaultAccountName = "flutter_secure_storage_service"

  /// Account prefix of the companion items that hold the wrapped keys of
  /// Secure Enclave values (`useSecureEnclave`).
  static let wrappedKeyPrefix = "fss.wrapped."

  static let methods = [readAll, delete]

  static func run(_ method: String, _ args: [String: Any]) throws -> Any? {
    let service = nonEmpty(args[argAccountName] as? String) ?? defaultAccountName
    let source = FssKeychainSource(
      service: service, accessGroup: nonEmpty(args[argGroupId] as? String))
    switch method {
    case readAll:
      return try source.readAll()
    case delete:
      guard let keys = args[argKeys] as? [String] else {
        throw CrossvaultError.invalidArgument("fssKeys must be a list of strings.")
      }
      try source.delete(keys)
      return nil
    default:
      return FlutterMethodNotImplemented
    }
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let value = value, !value.isEmpty else { return nil }
    return value
  }
}

/// flutter_secure_storage's items of one service and access group.
struct FssKeychainSource {
  let service: String
  let accessGroup: String?

  enum Keychain {
    /// The iOS keychain, or the macOS data-protection keychain.
    case dataProtection
    /// The macOS file-based keychain (`usesDataProtectionKeychain: false`).
    case file
  }

  private var keychains: [Keychain] {
    #if os(macOS)
      return [.dataProtection, .file]
    #else
      return [.dataProtection]
    #endif
  }

  private func query(_ keychain: Keychain, account: String? = nil) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
    ]
    if let account = account { query[kSecAttrAccount as String] = account }
    if let group = accessGroup { query[kSecAttrAccessGroup as String] = group }
    if keychain == .dataProtection {
      query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
      #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
      #endif
    }
    return query
  }

  /// A context that makes the Keychain fail instead of showing a prompt.
  private func noPrompt() -> LAContext {
    let context = LAContext()
    context.interactionNotAllowed = true
    return context
  }

  /// Whether a failure means this keychain cannot hold the app's items at
  /// all: an unsigned macOS app has no data-protection keychain, so
  /// flutter_secure_storage could not have written there either.
  private func isUnavailable(_ status: OSStatus, _ keychain: Keychain) -> Bool {
    #if os(macOS)
      return keychain == .dataProtection && status == errSecMissingEntitlement
    #else
      return false
    #endif
  }

  func readAll() throws -> [String: Any] {
    var values: [String: String] = [:]
    var failures: [String: [String: String]] = [:]

    for keychain in keychains {
      guard let accounts = try accounts(in: keychain) else { continue }
      let all = Set(accounts)
      for account in accounts where !account.hasPrefix(FssKeychain.wrappedKeyPrefix) {
        // The first keychain wins, as in flutter_secure_storage.
        if values[account] != nil || failures[account] != nil { continue }
        if all.contains(FssKeychain.wrappedKeyPrefix + account) {
          failures[account] = failure(
            .unsupported,
            "'\(account)' is encrypted with a Secure Enclave key (useSecureEnclave), "
              + "which the import cannot use.")
          continue
        }
        do {
          guard let data = try copyData(account, in: keychain) else { continue }
          guard let value = String(data: data, encoding: .utf8) else {
            failures[account] = failure(.dataCorrupted, "'\(account)' is not valid UTF-8.")
            continue
          }
          values[account] = value
        } catch let error as CrossvaultError {
          var message = error.message
          if error.code == .deviceLocked {
            message += " The item may also be protected by user presence or biometrics;"
              + " the import never shows a prompt."
          }
          failures[account] = failure(error.code, message)
        }
      }
    }
    return [FssKeychain.resultValues: values, FssKeychain.resultFailures: failures]
  }

  func delete(_ keys: [String]) throws {
    for keychain in keychains {
      for key in keys {
        // The macOS file keychain may delete one match per call.
        let attempts = keychain == .file ? 100 : 1
        loop: for _ in 0..<attempts {
          let status = SecItemDelete(query(keychain, account: key) as CFDictionary)
          switch status {
          case errSecSuccess: continue
          case errSecItemNotFound: break loop
          default:
            if isUnavailable(status, keychain) { break loop }
            throw CrossvaultError.keychain(status, "delete")
          }
        }
      }
    }
  }

  /// The accounts of the service in [keychain], or `nil` when that keychain
  /// is not available to the app.
  private func accounts(in keychain: Keychain) throws -> [String]? {
    var q = query(keychain)
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitAll
    q[kSecUseAuthenticationContext as String] = noPrompt()
    var result: AnyObject?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    if isUnavailable(status, keychain) { return nil }
    guard status == errSecSuccess else { throw CrossvaultError.keychain(status, "list") }

    var accounts: [String] = []
    var seen = Set<String>()
    for item in result as? [[String: Any]] ?? [] {
      let raw = item[kSecAttrAccount as String]
      let account = raw as? String ?? (raw as? Data).flatMap { String(data: $0, encoding: .utf8) }
      guard let account = account, seen.insert(account).inserted else { continue }
      accounts.append(account)
    }
    return accounts
  }

  private func copyData(_ account: String, in keychain: Keychain) throws -> Data? {
    var q = query(keychain, account: account)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    q[kSecUseAuthenticationContext as String] = noPrompt()
    var result: AnyObject?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      guard let data = result as? Data else {
        throw CrossvaultError(
          code: .dataCorrupted, message: "Keychain item '\(account)' has no data.",
          nativeType: "SecItemCopyMatching")
      }
      return data
    case errSecItemNotFound:
      return nil
    default:
      throw CrossvaultError.keychain(status, "read")
    }
  }

  private func failure(_ code: CrossvaultErrorCode, _ message: String) -> [String: String] {
    [FssKeychain.failureCode: code.rawValue, FssKeychain.failureMessage: message]
  }
}
