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
import LocalAuthentication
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
  static let authenticationAvailability = "authenticationAvailability"

  static let argKey = "key"
  static let argValue = "value"
  static let argKeyPrefix = "keyPrefix"
  static let argService = "service"
  static let argAccessGroup = "accessGroup"
  static let argAccessibility = "accessibility"
  static let argSynchronizable = "synchronizable"
  static let argUseDataProtectionKeychain = "useDataProtectionKeychain"
  static let argMigrateFromFileKeychain = "migrateFromFileKeychain"
  static let argRequireAuthentication = "requireAuthentication"
  static let argPromptReason = "promptReason"
  static let argPromptCancel = "promptCancel"

  static let detailNativeStatus = "nativeStatus"
  static let detailNativeType = "nativeType"
  static let detailUnreadableKeys = "unreadableKeys"

  static let defaultService = "io.alexmelnyk.crossvault"
  static let defaultPromptReason = "Unlock your saved data."
  static let defaultPromptCancel = "Cancel"
}

/// `CrossvaultAuthentication` wire names.
enum AuthenticationRequirement: String {
  case none
  case biometricOrDeviceCredential
  case biometricOnly

  /// Marker stored in `kSecAttrDescription` of a protected item, so that
  /// crossvault can tell a protected item from a plain one without reading
  /// its data (see STORAGE_LAYOUT.md).
  var marker: String { "crossvault:\(rawValue)" }
}

/// `AuthenticationAvailability` wire names.
enum AuthenticationAvailability: String {
  case none
  case deviceCredential
  case biometric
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
  /// Protection of the items `set` writes.
  let requirement: AuthenticationRequirement
  /// `LAContext.localizedReason` of the prompt.
  let promptReason: String
  /// `LAContext.localizedCancelTitle` of the prompt.
  let promptCancel: String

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

    let requirementName = args[CrossvaultChannel.argRequireAuthentication] as? String ?? "none"
    guard let requirement = AuthenticationRequirement(rawValue: requirementName) else {
      throw CrossvaultError.invalidArgument("Unknown requireAuthentication '\(requirementName)'.")
    }
    self.requirement = requirement
    if requirement != .none && synchronizable {
      throw CrossvaultError.invalidArgument(
        "synchronizable cannot be combined with requireAuthentication: protected items never sync."
      )
    }
    if requirement != .none && !useDataProtectionKeychain {
      throw CrossvaultError.invalidArgument(
        "requireAuthentication needs useDataProtectionKeychain: the file-based keychain has no"
          + " biometric access control.")
    }
    let reason = args[CrossvaultChannel.argPromptReason] as? String ?? ""
    promptReason = reason.isEmpty ? CrossvaultChannel.defaultPromptReason : reason
    let cancel = args[CrossvaultChannel.argPromptCancel] as? String ?? ""
    promptCancel = cancel.isEmpty ? CrossvaultChannel.defaultPromptCancel : cancel
  }
}

// MARK: - User authentication

/// LocalAuthentication checks. None of them prompts.
enum Authentication {
  /// The policy that matches a requirement.
  static func policy(for requirement: AuthenticationRequirement) -> LAPolicy {
    requirement == .biometricOnly
      ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
  }

  /// What the device offers now.
  static func availability(_ options: KeychainOptions) -> AuthenticationAvailability {
    if !options.useDataProtectionKeychain { return .none }
    if usable(.deviceOwnerAuthenticationWithBiometrics) == nil { return .biometric }
    if usable(.deviceOwnerAuthentication) == nil { return .deviceCredential }
    return .none
  }

  /// Throws `keystoreUnavailable` when a value cannot be bound to
  /// `requirement` on this device.
  static func check(_ requirement: AuthenticationRequirement) throws {
    guard requirement != .none, let error = usable(policy(for: requirement)) else { return }
    throw CrossvaultError(
      code: .keystoreUnavailable,
      message: "requireAuthentication \(requirement.rawValue) is not available on this device: "
        + "\(error.localizedDescription) (LAError \(error.code)). The value was not stored.",
      status: OSStatus(truncatingIfNeeded: error.code),
      nativeType: LAErrorDomain)
  }

  /// `nil` when the policy can be evaluated now, or after a lockout (the
  /// biometric is still enrolled; the lockout ends with the passcode).
  private static func usable(_ policy: LAPolicy) -> NSError? {
    var error: NSError?
    if LAContext().canEvaluatePolicy(policy, error: &error) { return nil }
    guard let error = error else {
      return NSError(domain: LAErrorDomain, code: LAError.Code.notInteractive.rawValue)
    }
    if error.code == LAError.Code.biometryLockout.rawValue { return nil }
    return error
  }

  /// A context that never shows UI: queries that would need the user fail
  /// instead of prompting.
  static func silentContext() -> LAContext {
    let context = LAContext()
    context.interactionNotAllowed = true
    return context
  }

  /// A context for reads, with the prompt texts. One context per call, so a
  /// call that reads several protected items prompts once.
  static func promptContext(_ options: KeychainOptions) -> LAContext {
    let context = LAContext()
    context.localizedReason = options.promptReason
    context.localizedCancelTitle = options.promptCancel
    return context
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
  ///
  /// `context` is attached as `kSecUseAuthenticationContext` (not for the
  /// file keychain, which has no access control): a silent context for
  /// queries that must never prompt, a prompt context for reads.
  func query(
    account: String? = nil, in keychain: Keychain = .main, sync: SyncMatch = .any,
    context: LAContext? = nil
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
    if isFileKeychain(keychain) {
      // The file keychain has no synchronizable items; adding the attribute
      // there would route the query to the data-protection keychain.
      // Without kSecUseDataProtectionKeychain a query is not limited to the
      // file keychain: SecItemDelete can also remove matching
      // data-protection items. Say false explicitly.
      #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = false
      #endif
    } else {
      switch sync {
      case .any: query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
      case .exactly(let value): query[kSecAttrSynchronizable as String] = value
      }
      #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
      #endif
      if let context = context {
        query[kSecUseAuthenticationContext as String] = context
      }
    }
    return query
  }

  /// Whether a query for `keychain` goes to the macOS file keychain. Never
  /// true on iOS, which has only one keychain.
  func isFileKeychain(_ keychain: Keychain) -> Bool {
    #if os(macOS)
      return keychain == .legacyFile || mainIsFileKeychain
    #else
      return false
    #endif
  }

  // MARK: Operations

  func exists(_ key: String) throws -> Bool {
    if try itemExists(key, in: .main) { return true }
    if options.migrateFromFileKeychain {
      return try itemExists(key, in: .legacyFile)
    }
    return false
  }

  /// Prompts when the item is protected.
  func get(_ key: String) throws -> String? {
    if let data = try copyData(key, in: .main, context: Authentication.promptContext(options)) {
      return try decode(data, key: key)
    }
    if try isProtected(key) {
      // Listed but its data is gone: the biometric set changed.
      throw Self.invalidated(key)
    }
    if options.migrateFromFileKeychain, let data = try copyData(key, in: .legacyFile) {
      try migrate(key, data: data)
      return try decode(data, key: key)
    }
    return nil
  }

  /// Never prompts.
  func set(_ key: String, _ value: String) throws {
    if options.requirement != .none {
      try writeProtected(key, data: Data(value.utf8))
      return
    }
    if !mainIsFileKeychain, try isProtected(key) {
      // Updating a protected item would need the user, and would keep its
      // access control. Replace it with a plain item instead.
      try deleteItems(query(account: key, context: Authentication.silentContext()), "replace")
    }
    try write(key, data: Data(value.utf8))
  }

  func delete(_ key: String) throws {
    try deleteItems(query(account: key, context: Authentication.silentContext()), "delete")
    if options.migrateFromFileKeychain {
      // A copy left in the file keychain would come back on the next read.
      try deleteItems(query(account: key, in: .legacyFile), "delete")
    }
  }

  /// Prompts once when any matching item is protected (one shared context;
  /// a mix of `userPresence` and `biometryCurrentSet` items may prompt
  /// twice).
  func readAll(prefix: String?) throws -> [String: String] {
    var values: [String: String] = [:]
    var unreadable: [String] = []
    var firstError: CrossvaultError?
    let context = Authentication.promptContext(options)

    for item in try items(in: .main, prefix: prefix) where values[item.key] == nil {
      let key = item.key
      do {
        guard let data = try copyData(key, in: .main, context: context) else {
          if item.protected { throw Self.invalidated(key) }
          continue  // deleted meanwhile
        }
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
    let context = Authentication.silentContext()
    for keychain in keychains {
      if prefix == nil || prefix == "" {
        try deleteItems(query(in: keychain, context: context), "deleteAll")
      } else {
        for key in try accounts(in: keychain, prefix: prefix) {
          try deleteItems(query(account: key, in: keychain, context: context), "deleteAll")
        }
      }
    }
  }

  // MARK: Helpers

  /// Never prompts: asks for attributes only, with a silent context.
  private func itemExists(_ key: String, in keychain: Keychain) throws -> Bool {
    var q = query(account: key, in: keychain, context: Authentication.silentContext())
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: AnyObject?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    switch status {
    case errSecSuccess: return true
    case errSecItemNotFound: return false
    default: throw CrossvaultError.keychain(status, "lookup")
    }
  }

  /// Whether the main keychain holds a protected item (crossvault marker in
  /// `kSecAttrDescription`) for `key`. Never prompts.
  private func isProtected(_ key: String) throws -> Bool {
    guard !mainIsFileKeychain else { return false }
    var q = query(account: key, context: Authentication.silentContext())
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitAll
    var result: AnyObject?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return false }
    guard status == errSecSuccess else { throw CrossvaultError.keychain(status, "lookup") }
    return (result as? [[String: Any]] ?? []).contains(where: Self.isProtectedItem)
  }

  private static func isProtectedItem(_ attributes: [String: Any]) -> Bool {
    guard let description = attributes[kSecAttrDescription as String] as? String else {
      return false
    }
    return description == AuthenticationRequirement.biometricOrDeviceCredential.marker
      || description == AuthenticationRequirement.biometricOnly.marker
  }

  private static func invalidated(_ key: String) -> CrossvaultError {
    CrossvaultError(
      code: .keyInvalidated,
      message: "Keychain item '\(key)' is protected and can no longer be read: the biometric"
        + " set changed since it was written. Delete it and write it again.",
      status: errSecItemNotFound,
      nativeType: NSOSStatusErrorDomain)
  }

  /// Replaces the item with one bound to `options.requirement`
  /// (`SecAccessControl`, `.userPresence` or `.biometryCurrentSet`). Never
  /// prompts. The old item is deleted first: an ACL item cannot be updated
  /// without the user.
  private func writeProtected(_ key: String, data: Data) throws {
    try Authentication.check(options.requirement)
    let flags: SecAccessControlCreateFlags =
      options.requirement == .biometricOnly ? .biometryCurrentSet : .userPresence
    var error: Unmanaged<CFError>?
    guard
      let access = SecAccessControlCreateWithFlags(
        kCFAllocatorDefault, options.accessible, flags, &error)
    else {
      let reason = error.map { ($0.takeRetainedValue() as Error).localizedDescription } ?? "?"
      throw CrossvaultError.invalidArgument(
        "Cannot bind the item to user authentication with this accessibility: \(reason)")
    }
    try deleteItems(query(account: key, context: Authentication.silentContext()), "replace")
    var add = query(account: key, sync: .exactly(false))
    add[kSecAttrAccessControl as String] = access
    add[kSecAttrDescription as String] = options.requirement.marker
    add[kSecValueData as String] = data
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else { throw CrossvaultError.keychain(status, "add") }
  }

  private func copyData(_ key: String, in keychain: Keychain, context: LAContext? = nil) throws
    -> Data?
  {
    var q = query(account: key, in: keychain, context: context)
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
    try items(in: keychain, prefix: prefix).map { $0.key }
  }

  /// The items in a keychain, filtered by prefix (case-sensitive), and
  /// whether each is protected. Reads attributes only; never prompts.
  private func items(in keychain: Keychain, prefix: String?) throws
    -> [(key: String, protected: Bool)]
  {
    var q = query(in: keychain, context: Authentication.silentContext())
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitAll
    var result: AnyObject?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess else { throw CrossvaultError.keychain(status, "list") }

    var found: [(key: String, protected: Bool)] = []
    var index: [String: Int] = [:]
    for item in result as? [[String: Any]] ?? [] {
      let raw = item[kSecAttrAccount as String]
      let key = raw as? String ?? (raw as? Data).flatMap { String(data: $0, encoding: .utf8) }
      guard let key = key else { continue }
      if let prefix = prefix, !key.hasPrefix(prefix) { continue }
      let protected = Self.isProtectedItem(item)
      if let existing = index[key] {
        if protected { found[existing].protected = true }
        continue
      }
      index[key] = found.count
      found.append((key: key, protected: protected))
    }
    return found
  }

  /// Deletes every item a query built by `query(account:in:sync:)` matches.
  /// Internal, not private, for the Swift tests.
  func deleteItems(_ query: [String: Any], _ operation: String) throws {
    #if os(macOS)
      if Self.isFileKeychainQuery(query) {
        try deleteFileKeychainItems(query, operation)
        return
      }
    #endif
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw CrossvaultError.keychain(status, operation)
    }
  }

  #if os(macOS)
    /// Whether a query built by `query(account:in:sync:)` goes to the macOS
    /// file keychain.
    static func isFileKeychainQuery(_ query: [String: Any]) -> Bool {
      return (query[kSecUseDataProtectionKeychain as String] as? Bool) == false
    }

    /// Persistent references of the items a query matches.
    func persistentRefs(_ query: [String: Any], _ operation: String) throws -> [Data] {
      var q = query
      q[kSecReturnPersistentRef as String] = true
      q[kSecMatchLimit as String] = kSecMatchLimitAll
      var result: AnyObject?
      let status = SecItemCopyMatching(q as CFDictionary, &result)
      switch status {
      case errSecSuccess:
        if let refs = result as? [Data] { return refs }
        if let ref = result as? Data { return [ref] }
        return []
      case errSecItemNotFound:
        return []
      default:
        throw CrossvaultError.keychain(status, operation)
      }
    }

    /// References of the data-protection items with the attributes of a
    /// file-keychain query. A file-keychain delete never removes them.
    /// Empty when the app cannot use the data-protection keychain (an
    /// unsigned build): it then cannot delete items there either.
    func dataProtectionRefs(like fileQuery: [String: Any], _ operation: String) throws
      -> Set<Data>
    {
      var q = fileQuery
      q[kSecUseDataProtectionKeychain as String] = true
      q[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
      // Protected items are listed too, never unlocked: no prompt.
      q[kSecUseAuthenticationContext as String] = Authentication.silentContext()
      do {
        return Set(try persistentRefs(q, operation))
      } catch let error as CrossvaultError
        where error.status == errSecMissingEntitlement || error.status == errSecNotAvailable
      {
        return []
      }
    }

    /// Deletes the file-keychain items a query matches one at a time, by
    /// persistent reference.
    ///
    /// SecItemDelete with attributes is not reliable here: through the
    /// file-keychain shim it can also remove data-protection items with the
    /// same service and account (2.0.0 lost migrated values that way), and
    /// it may remove only one match per call. A persistent reference names
    /// one item in one keychain. References that a data-protection lookup
    /// also returns are skipped. With `only`, nothing outside that list is
    /// deleted.
    func deleteFileKeychainItems(
      _ query: [String: Any], _ operation: String, only allowed: [Data]? = nil
    ) throws {
      let keep = try dataProtectionRefs(like: query, operation)
      // Look again after each pass in case an item was not removed; the cap
      // guards against a keychain that keeps reporting success.
      for _ in 0..<3 {
        var refs = try persistentRefs(query, operation).filter { !keep.contains($0) }
        if let allowed = allowed { refs = refs.filter { allowed.contains($0) } }
        if refs.isEmpty { return }
        for ref in refs {
          let byRef: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecValuePersistentRef as String: ref,
            kSecUseDataProtectionKeychain as String: false,
          ]
          let status = SecItemDelete(byRef as CFDictionary)
          guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CrossvaultError.keychain(status, operation)
          }
        }
      }
    }
  #endif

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
    let updateQuery = query(
      account: key, sync: .exactly(sync), context: Authentication.silentContext())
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
    try deleteItems(query(account: key, context: Authentication.silentContext()), "replace")
    status = SecItemAdd(addQuery as CFDictionary, nil)
    guard status == errSecSuccess else { throw CrossvaultError.keychain(status, "add") }
  }

  /// Deletes the item with the opposite sync flag, if any.
  private func removeTwin(_ key: String) throws {
    guard !mainIsFileKeychain else { return }
    try deleteItems(
      query(
        account: key, sync: .exactly(!options.synchronizable),
        context: Authentication.silentContext()), "update")
  }

  /// Moves an item from the macOS file keychain into the data-protection
  /// keychain: list the old item, write the copy, read it back and compare,
  /// then delete only the listed file-keychain item, and check the copy is
  /// still there. A failed copy leaves the old item in place and throws.
  /// Only reached on macOS: `migrateFromFileKeychain` is always false on iOS.
  private func migrate(_ key: String, data: Data) throws {
    #if os(macOS)
      let legacyQuery = query(account: key, in: .legacyFile)
      // Listed before the copy exists, so the list cannot contain the copy.
      // If the list cannot be read, nothing is deleted.
      let legacyRefs = (try? persistentRefs(legacyQuery, "migrate")) ?? []

      try write(key, data: data)
      try checkCopy(key, data)

      // The value is safe in the data-protection keychain now. If the old
      // item cannot be deleted, it is retried by the next delete.
      if !legacyRefs.isEmpty {
        try? deleteFileKeychainItems(legacyQuery, "migrate", only: legacyRefs)
      }

      // The copy must outlive the delete. If it did not, write it again
      // from the value read before.
      if (try? copyData(key, in: .main)) != data {
        try write(key, data: data)
        try checkCopy(key, data)
      }
    #else
      throw CrossvaultError(
        code: .unsupported, message: "iOS has no file keychain to migrate from.")
    #endif
  }

  private func checkCopy(_ key: String, _ data: Data) throws {
    guard try copyData(key, in: .main) == data else {
      throw CrossvaultError(
        code: .dataCorrupted,
        message: "Moving '\(key)' from the file keychain failed: the copy does not match.",
        nativeType: "KeychainMigration")
    }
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
      CrossvaultChannel.authenticationAvailability,
    ] + FssKeychain.methods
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
    if FssKeychain.methods.contains(method) { return try FssKeychain.run(method, args) }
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
    case CrossvaultChannel.authenticationAvailability:
      return Authentication.availability(store.options).rawValue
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
