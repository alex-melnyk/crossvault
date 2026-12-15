// Keychain implementation shared by crossvault_ios and crossvault_macos.
//
// This file is identical in
//   crossvault_ios/ios/Classes/CrossvaultKeychain.swift
//   crossvault_macos/macos/Classes/CrossvaultKeychain.swift
// Edit both together; a unit test in crossvault_macos checks that they match.
//
// The item layout is a stable contract, see crossvault/STORAGE_LAYOUT.md.

#if os(iOS)
  import Flutter
#elseif os(macOS)
  import FlutterMacOS
#endif
import Foundation
import Security

// MARK: - Channel contract

/// Method and argument names of the `crossvault` method channel. Must match
/// `CrossvaultChannel` in crossvault_platform_interface.
enum CrossvaultChannel {
  static let name = "crossvault"

  static let existsKey = "existsKey"
  static let getValue = "getValue"
  static let setValue = "setValue"
  static let deleteValue = "deleteValue"
  static let readAll = "readAll"
  static let deleteAll = "deleteAll"

  static let argKey = "key"
  static let argValue = "value"
  static let argKeyPrefix = "keyPrefix"
  static let argService = "service"
  static let argAccessGroup = "accessGroup"
  static let argAccessibility = "accessibility"
  static let argSynchronizable = "synchronizable"
  static let argUseDataProtectionKeychain = "useDataProtectionKeychain"
  static let argMigrateFromFileKeychain = "migrateFromFileKeychain"

  static let detailNativeStatus = "nativeStatus"
  static let detailNativeType = "nativeType"
  static let detailUnreadableKeys = "unreadableKeys"

  static let defaultService = "io.alexmelnyk.crossvault"
}

/// `CrossvaultErrorCode` wire names.
enum CrossvaultErrorCode: String {
  case itemNotFound
  case authFailed
  case deviceLocked
  case keystoreUnavailable
  case keyInvalidated
  case dataCorrupted
  case storageFull
  case valueTooLarge
  case missingEntitlement
  case invalidArgument
  case unsupported
  case unknown
}

// MARK: - Errors

struct CrossvaultError: Error {
  let code: CrossvaultErrorCode
  let message: String
  var status: OSStatus?
  var nativeType: String?
  var unreadableKeys: [String]?

  static func invalidArgument(_ message: String) -> CrossvaultError {
    CrossvaultError(code: .invalidArgument, message: message)
  }

  /// Maps a Security framework status to a contract error.
  ///
  /// `errSecItemNotFound` never reaches this: callers turn it into `nil`,
  /// `false` or success.
  static func keychain(_ status: OSStatus, _ operation: String) -> CrossvaultError {
    let code: CrossvaultErrorCode
    var hint = ""
    switch status {
    case errSecInteractionNotAllowed:
      code = .deviceLocked
      hint = " The device is locked; the item still exists. Retry after unlock."
    case errSecAuthFailed, errSecUserCanceled, -25315 /* errSecInteractionRequired */:
      code = .authFailed
    case errSecDecode:
      code = .dataCorrupted
    case errSecMissingEntitlement:
      code = .missingEntitlement
      #if os(macOS)
        hint =
          " The data-protection keychain needs a signed app with an application"
          + " identifier (and keychain-access-groups when accessGroup is set)."
          + " Sign the app, or pass MacOSOptions(useDataProtectionKeychain: false)"
          + " for unsigned local builds."
      #else
        hint =
          " Check the app's signing and its keychain-access-groups entitlement"
          + " (required when accessGroup is set)."
      #endif
    case errSecParam:
      code = .invalidArgument
    case -34 /* errSecDiskFull */:
      code = .storageFull
    case -25302 /* errSecDataTooLarge */:
      code = .valueTooLarge
    case errSecNotAvailable, errSecNoSuchKeychain:
      code = .keystoreUnavailable
    default:
      code = .unknown
    }
    let text = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
    return CrossvaultError(
      code: code,
      message: "Keychain \(operation) failed: \(text) (\(status)).\(hint)",
      status: status,
      nativeType: NSOSStatusErrorDomain)
  }

  var flutterError: FlutterError {
    var details: [String: Any] = [:]
    if let status = status { details[CrossvaultChannel.detailNativeStatus] = Int(status) }
    if let nativeType = nativeType { details[CrossvaultChannel.detailNativeType] = nativeType }
    if let keys = unreadableKeys { details[CrossvaultChannel.detailUnreadableKeys] = keys }
    return FlutterError(
      code: code.rawValue, message: message, details: details.isEmpty ? nil : details)
  }
}

// MARK: - Options

/// Options of one call, parsed from the channel arguments. Missing keys fall
/// back to the documented defaults.
struct KeychainOptions {
  let service: String
  let accessGroup: String?
  let accessible: CFString
  let synchronizable: Bool
  /// macOS only; always `true` on iOS (the iOS keychain is the
  /// data-protection keychain).
  let useDataProtectionKeychain: Bool
  /// macOS only; always `false` on iOS.
  let migrateFromFileKeychain: Bool

  // Raw values of kSecAttrAccessibleAlways / AlwaysThisDeviceOnly. Apple
  // deprecated the constants; the raw values avoid the build warning.
  private static let accessibleAlways = "dk" as CFString
  private static let accessibleAlwaysThisDeviceOnly = "dku" as CFString

  static func accessible(named name: String) -> CFString? {
    switch name {
    case "whenUnlocked": return kSecAttrAccessibleWhenUnlocked
    case "afterFirstUnlock": return kSecAttrAccessibleAfterFirstUnlock
    case "always": return accessibleAlways
    case "whenUnlockedThisDeviceOnly": return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    case "afterFirstUnlockThisDeviceOnly": return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    case "alwaysThisDeviceOnly": return accessibleAlwaysThisDeviceOnly
    case "whenPasscodeSetThisDeviceOnly": return kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    default: return nil
    }
  }

  init(_ args: [String: Any]) throws {
    let service = args[CrossvaultChannel.argService] as? String ?? CrossvaultChannel.defaultService
    guard !service.isEmpty else { throw CrossvaultError.invalidArgument("service must not be empty.") }
    self.service = service

    if let group = args[CrossvaultChannel.argAccessGroup] as? String, !group.isEmpty {
      accessGroup = group
    } else {
      accessGroup = nil
    }

    let accessibilityName =
      args[CrossvaultChannel.argAccessibility] as? String ?? "afterFirstUnlockThisDeviceOnly"
    guard let accessible = Self.accessible(named: accessibilityName) else {
      throw CrossvaultError.invalidArgument("Unknown accessibility '\(accessibilityName)'.")
    }
    self.accessible = accessible

    synchronizable = args[CrossvaultChannel.argSynchronizable] as? Bool ?? false
    if synchronizable && accessibilityName.hasSuffix("ThisDeviceOnly") {
      throw CrossvaultError.invalidArgument(
        "synchronizable cannot be combined with \(accessibilityName).")
    }

    #if os(macOS)
      useDataProtectionKeychain = args[CrossvaultChannel.argUseDataProtectionKeychain] as? Bool ?? true
      migrateFromFileKeychain =
        useDataProtectionKeychain
        && (args[CrossvaultChannel.argMigrateFromFileKeychain] as? Bool ?? true)
      if synchronizable && !useDataProtectionKeychain {
        throw CrossvaultError.invalidArgument(
          "synchronizable requires useDataProtectionKeychain.")
      }
    #else
      useDataProtectionKeychain = true
      migrateFromFileKeychain = false
    #endif
  }
}

// MARK: - Keychain store

/// Synchronous keychain operations for one store (service + access group).
///
/// Not thread-safe on its own: `CrossvaultMethodHandler` runs every call on
/// one serial queue.
struct KeychainStore {
  let options: KeychainOptions

  /// Which keychain a query goes to. On iOS there is only `.main`.
  enum Keychain {
    /// iOS keychain, or the macOS data-protection keychain, or the macOS
    /// file keychain when `useDataProtectionKeychain` is off.
    case main
    /// macOS file-based keychain, as a migration source.
    case legacyFile
  }

  /// Sync flag a match query uses.
  enum SyncMatch {
    case any
    case exactly(Bool)
  }

  private var mainIsFileKeychain: Bool {
    #if os(macOS)
      return !options.useDataProtectionKeychain
    #else
      return false
    #endif
  }

  // MARK: Queries

  /// Query matching the items of this store, optionally one account.
  func query(
    account: String? = nil, in keychain: Keychain = .main, sync: SyncMatch = .any
  ) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: options.service,
    ]
    if let account = account {
      query[kSecAttrAccount as String] = account
    }
    if let group = options.accessGroup {
      query[kSecAttrAccessGroup as String] = group
    }
    let fileKeychain = keychain == .legacyFile || mainIsFileKeychain
    if !fileKeychain {
      // The file keychain has no synchronizable items; adding the attribute
      // there would route the query to the data-protection keychain.
      switch sync {
      case .any: query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
      case .exactly(let value): query[kSecAttrSynchronizable as String] = value
      }
      #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
      #endif
    }
    return query
  }

  // MARK: Operations

  func exists(_ key: String) throws -> Bool {
    if try itemExists(key, in: .main) { return true }
    if options.migrateFromFileKeychain {
      return try itemExists(key, in: .legacyFile)
    }
    return false
  }

  func get(_ key: String) throws -> String? {
    if let data = try copyData(key, in: .main) {
      return try decode(data, key: key)
    }
    if options.migrateFromFileKeychain, let data = try copyData(key, in: .legacyFile) {
      try migrate(key, data: data)
      return try decode(data, key: key)
    }
    return nil
  }

  func set(_ key: String, _ value: String) throws {
    try write(key, data: Data(value.utf8))
  }

  func delete(_ key: String) throws {
    try deleteItems(query(account: key), "delete")
    if options.migrateFromFileKeychain {
      // A copy left in the file keychain would come back on the next read.
      try deleteItems(query(account: key, in: .legacyFile), "delete")
    }
  }

  func readAll(prefix: String?) throws -> [String: String] {
    var values: [String: String] = [:]
    var unreadable: [String] = []
    var firstError: CrossvaultError?

    for key in try accounts(in: .main, prefix: prefix) where values[key] == nil {
      do {
        guard let data = try copyData(key, in: .main) else { continue }  // deleted meanwhile
        values[key] = try decode(data, key: key)
      } catch let error as CrossvaultError
        where error.code == .dataCorrupted || error.code == .keyInvalidated
      {
        unreadable.append(key)
        firstError = firstError ?? error
      }
    }

    if options.migrateFromFileKeychain {
      for key in try accounts(in: .legacyFile, prefix: prefix) where values[key] == nil {
        guard !unreadable.contains(key), let data = try copyData(key, in: .legacyFile) else {
          continue
        }
        do {
          let value = try decode(data, key: key)
          try migrate(key, data: data)
          values[key] = value
        } catch let error as CrossvaultError where error.code == .dataCorrupted {
          unreadable.append(key)
          firstError = firstError ?? error
        }
      }
    }

    if !unreadable.isEmpty {
      var error = CrossvaultError(
        code: firstError?.code ?? .dataCorrupted,
        message: "readAll could not read \(unreadable.count) item(s): "
          + unreadable.joined(separator: ", "),
        status: firstError?.status,
        nativeType: firstError?.nativeType)
      error.unreadableKeys = unreadable
      throw error
    }
    return values
  }

  func deleteAll(prefix: String?) throws {
    var keychains: [Keychain] = [.main]
    if options.migrateFromFileKeychain { keychains.append(.legacyFile) }
    for keychain in keychains {
      if prefix == nil || prefix == "" {
        try deleteItems(query(in: keychain), "deleteAll")
      } else {
        for key in try accounts(in: keychain, prefix: prefix) {
          try deleteItems(query(account: key, in: keychain), "deleteAll")
        }
      }
    }
  }

  // MARK: Helpers

  private func itemExists(_ key: String, in keychain: Keychain) throws -> Bool {
    var q = query(account: key, in: keychain)
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    let status = SecItemCopyMatching(q as CFDictionary, nil)
    switch status {
    case errSecSuccess: return true
    case errSecItemNotFound: return false
    default: throw CrossvaultError.keychain(status, "lookup")
    }
  }

  private func copyData(_ key: String, in keychain: Keychain) throws -> Data? {
    var q = query(account: key, in: keychain)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: AnyObject?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      guard let data = result as? Data else {
        throw CrossvaultError(
          code: .dataCorrupted, message: "Keychain item '\(key)' has no data.",
          nativeType: "SecItemCopyMatching")
      }
      return data
    case errSecItemNotFound:
      return nil
    default:
      throw CrossvaultError.keychain(status, "read")
    }
  }

  private func decode(_ data: Data, key: String) throws -> String {
    guard let value = String(data: data, encoding: .utf8) else {
      throw CrossvaultError(
        code: .dataCorrupted, message: "Keychain item '\(key)' is not valid UTF-8.",
        nativeType: "String.Encoding.utf8")
    }
    return value
  }

  /// Keys of the items in a keychain, filtered by prefix (case-sensitive).
  private func accounts(in keychain: Keychain, prefix: String?) throws -> [String] {
    var q = query(in: keychain)
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitAll
    var result: AnyObject?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess else { throw CrossvaultError.keychain(status, "list") }

    var keys: [String] = []
    var seen = Set<String>()
    for item in result as? [[String: Any]] ?? [] {
      let raw = item[kSecAttrAccount as String]
      let key = raw as? String ?? (raw as? Data).flatMap { String(data: $0, encoding: .utf8) }
      guard let key = key, seen.insert(key).inserted else { continue }
      if let prefix = prefix, !key.hasPrefix(prefix) { continue }
      keys.append(key)
    }
    return keys
  }

  private func deleteItems(_ query: [String: Any], _ operation: String) throws {
    // SecItemDelete removes every match in one call, except in the macOS
    // file keychain, which may remove only one. Repeat only there: the
    // data-protection keychain can keep reporting success for a query with
    // kSecAttrSynchronizableAny, and a loop would then spin. The cap guards
    // the file keychain the same way.
    let attempts = Self.isFileKeychainQuery(query) ? 10_000 : 1
    for _ in 0..<attempts {
      let status = SecItemDelete(query as CFDictionary)
      switch status {
      case errSecSuccess: continue
      case errSecItemNotFound: return
      default: throw CrossvaultError.keychain(status, operation)
      }
    }
  }

  /// Whether a query built by `query(account:in:sync:)` goes to the macOS
  /// file keychain.
  private static func isFileKeychainQuery(_ query: [String: Any]) -> Bool {
    #if os(macOS)
      return query[kSecUseDataProtectionKeychain as String] == nil
    #else
      return false
    #endif
  }

  /// Creates or replaces the item, so that afterwards exactly one item with
  /// the configured accessibility and sync flag holds `data`.
  private func write(_ key: String, data: Data) throws {
    let fileKeychain = mainIsFileKeychain
    let sync = options.synchronizable

    var attributes: [String: Any] = [kSecValueData as String: data]
    if !fileKeychain {
      attributes[kSecAttrAccessible as String] = options.accessible
    }

    // 1. Update an item with the same sync flag. kSecAttrAccessible is part
    //    of the update, so an item written by 1.x or another library moves
    //    to the configured class.
    let updateQuery = query(account: key, sync: .exactly(sync))
    var status = SecItemUpdate(updateQuery as CFDictionary, attributes as CFDictionary)
    if status == errSecSuccess {
      try removeTwin(key)
      return
    }
    guard status == errSecItemNotFound else { throw CrossvaultError.keychain(status, "update") }

    // 2. Add. An item with the other sync flag does not collide (the flag is
    //    part of the item's identity); it is removed after the add, so the
    //    value is never missing.
    var addQuery = query(account: key, sync: .exactly(sync))
    addQuery.merge(attributes) { _, new in new }
    status = SecItemAdd(addQuery as CFDictionary, nil)
    if status == errSecSuccess {
      try removeTwin(key)
      return
    }
    guard status == errSecDuplicateItem else { throw CrossvaultError.keychain(status, "add") }

    // 3. errSecDuplicateItem after errSecItemNotFound: an item exists that
    //    the update query does not match (for example one with a different
    //    access group default or written in another shape). Replace it.
    try deleteItems(query(account: key), "replace")
    status = SecItemAdd(addQuery as CFDictionary, nil)
    guard status == errSecSuccess else { throw CrossvaultError.keychain(status, "add") }
  }

  /// Deletes the item with the opposite sync flag, if any.
  private func removeTwin(_ key: String) throws {
    guard !mainIsFileKeychain else { return }
    try deleteItems(query(account: key, sync: .exactly(!options.synchronizable)), "update")
  }

  /// Moves an item from the macOS file keychain into the data-protection
  /// keychain: write, read back and compare, then delete the old item. A
  /// failed copy leaves the old item in place and throws.
  private func migrate(_ key: String, data: Data) throws {
    try write(key, data: data)
    guard try copyData(key, in: .main) == data else {
      throw CrossvaultError(
        code: .dataCorrupted,
        message: "Moving '\(key)' from the file keychain failed: the copy does not match.",
        nativeType: "KeychainMigration")
    }
    // The value is safe in the data-protection keychain now. If the old
    // item cannot be deleted, it is retried by the next delete.
    try? deleteItems(query(account: key, in: .legacyFile), "migrate")
  }
}

// MARK: - Method channel handler

/// Handles the `crossvault` method channel for one plugin instance.
///
/// Keychain calls run on one serial background queue shared by every
/// engine in the process, so operations never overlap; results are sent
/// back on the main thread.
final class CrossvaultMethodHandler {
  private static let queue = DispatchQueue(
    label: "io.alexmelnyk.crossvault.keychain", qos: .userInitiated)

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let method = call.method
    let args = call.arguments as? [String: Any] ?? [:]
    let known = [
      CrossvaultChannel.existsKey, CrossvaultChannel.getValue, CrossvaultChannel.setValue,
      CrossvaultChannel.deleteValue, CrossvaultChannel.readAll, CrossvaultChannel.deleteAll,
    ]
    guard known.contains(method) else {
      result(FlutterMethodNotImplemented)
      return
    }

    Self.queue.async {
      let reply: Any?
      do {
        reply = try Self.run(method, args)
      } catch let error as CrossvaultError {
        reply = error.flutterError
      } catch {
        reply = FlutterError(
          code: CrossvaultErrorCode.unknown.rawValue, message: "\(error)",
          details: [CrossvaultChannel.detailNativeType: String(describing: type(of: error))])
      }
      DispatchQueue.main.async { result(reply) }
    }
  }

  private static func run(_ method: String, _ args: [String: Any]) throws -> Any? {
    let store = KeychainStore(options: try KeychainOptions(args))
    switch method {
    case CrossvaultChannel.existsKey:
      return try store.exists(try key(args))
    case CrossvaultChannel.getValue:
      return try store.get(try key(args))
    case CrossvaultChannel.setValue:
      guard let value = args[CrossvaultChannel.argValue] as? String else {
        throw CrossvaultError.invalidArgument("value is required.")
      }
      try store.set(try key(args), value)
      return nil
    case CrossvaultChannel.deleteValue:
      try store.delete(try key(args))
      return nil
    case CrossvaultChannel.readAll:
      return try store.readAll(prefix: args[CrossvaultChannel.argKeyPrefix] as? String)
    case CrossvaultChannel.deleteAll:
      try store.deleteAll(prefix: args[CrossvaultChannel.argKeyPrefix] as? String)
      return nil
    default:
      return FlutterMethodNotImplemented
    }
  }

  private static func key(_ args: [String: Any]) throws -> String {
    guard let key = args[CrossvaultChannel.argKey] as? String, !key.isEmpty else {
      throw CrossvaultError.invalidArgument("key is required and must not be empty.")
    }
    return key
  }
}
