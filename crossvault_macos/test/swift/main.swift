// Swift tests for CrossvaultKeychain.swift on macOS. Build and run them with
// run_tests.sh; CI runs them in the "integration (macOS)" job.
//
// They use the login keychain of the user who runs them, with a service of
// their own, and remove their items at the end.
//
// What an unsigned build (CI) can check: every file-keychain query says
// kSecUseDataProtectionKeychain = false, items written the 1.x way are
// found and deleted through those queries, and a delete by persistent
// reference removes only the listed items. The migration itself needs the
// data-protection keychain, so a signed build; it is skipped without one.

import Foundation
import Security

var failures = 0

func check(_ ok: Bool, _ what: String, line: Int = #line) {
  if ok {
    print("ok   \(what)")
  } else {
    failures += 1
    print("FAIL \(what) (main.swift:\(line))")
  }
}

func attempt(_ what: String, line: Int = #line, _ body: () throws -> Void) {
  do {
    try body()
  } catch {
    failures += 1
    print("FAIL \(what): \(error) (main.swift:\(line))")
  }
}

let service = "io.alexmelnyk.crossvault.swift_test.\(getpid())"

func makeStore(dataProtection: Bool) -> KeychainStore {
  // The arguments are valid, so this never throws.
  // swiftlint:disable:next force_try
  let options = try! KeychainOptions([
    "service": service,
    "useDataProtectionKeychain": dataProtection,
    "migrateFromFileKeychain": true,
  ])
  return KeychainStore(options: options)
}

let dataProtection = makeStore(dataProtection: true)
let file = makeStore(dataProtection: false)

func dataProtectionFlag(_ query: [String: Any]) -> Bool? {
  query[kSecUseDataProtectionKeychain as String] as? Bool
}

// MARK: Query shapes

check(
  dataProtectionFlag(dataProtection.query(account: "k")) == true,
  "data-protection query: kSecUseDataProtectionKeychain = true")
check(
  dataProtection.query(account: "k")[kSecAttrSynchronizable as String] != nil,
  "data-protection query: kSecAttrSynchronizable set")
check(
  !KeychainStore.isFileKeychainQuery(dataProtection.query(account: "k")),
  "data-protection query: deleted with SecItemDelete")

let fileQueries: [(String, [String: Any])] = [
  ("legacy query for one key", dataProtection.query(account: "k", in: .legacyFile)),
  ("legacy query for all keys", dataProtection.query(in: .legacyFile)),
  (
    "legacy query with a sync flag",
    dataProtection.query(account: "k", in: .legacyFile, sync: .exactly(false))
  ),
  ("file store query for one key", file.query(account: "k")),
  ("file store query for all keys", file.query()),
  ("file store update query", file.query(account: "k", sync: .exactly(false))),
]
for (name, query) in fileQueries {
  check(dataProtectionFlag(query) == false, "\(name): kSecUseDataProtectionKeychain = false")
  check(query[kSecAttrSynchronizable as String] == nil, "\(name): no kSecAttrSynchronizable")
  check(KeychainStore.isFileKeychainQuery(query), "\(name): deleted by persistent reference")
}

// MARK: File keychain

/// Adds an item the way crossvault 1.x did on macOS: no
/// kSecUseDataProtectionKeychain, so it goes to the file keychain.
func add1x(_ account: String, _ value: String) -> OSStatus {
  let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: service,
    kSecAttrAccount as String: account,
    kSecValueData as String: Data(value.utf8),
    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
  ]
  return SecItemAdd(query as CFDictionary, nil)
}

/// Items a file-keychain-only query finds, -1 on error.
func fileCount(_ account: String?) -> Int {
  let query = dataProtection.query(account: account, in: .legacyFile)
  return (try? dataProtection.persistentRefs(query, "count").count) ?? -1
}

func dataProtectionCount(_ account: String) -> Int {
  let query = dataProtection.query(account: account)
  return (try? dataProtection.persistentRefs(query, "count").count) ?? -1
}

check(add1x("a", "1") == errSecSuccess, "1.x add a")
check(add1x("b", "2") == errSecSuccess, "1.x add b")
check(add1x("c", "3") == errSecSuccess, "1.x add c")
check(fileCount("a") == 1, "legacy query finds a 1.x item")
check(fileCount(nil) == 3, "legacy query finds all 1.x items of the service")
check((try? file.get("a")) == "1", "file store reads a 1.x item")

attempt("legacy delete of one key") {
  try dataProtection.deleteItems(dataProtection.query(account: "a", in: .legacyFile), "test")
}
check(fileCount("a") == 0, "legacy delete removes the item")
check(fileCount("b") == 1 && fileCount("c") == 1, "legacy delete keeps other keys")

attempt("delete limited to a list") {
  let listed = try dataProtection.persistentRefs(
    dataProtection.query(account: "b", in: .legacyFile), "test")
  check(listed.count == 1, "one reference for b")
  try dataProtection.deleteFileKeychainItems(
    dataProtection.query(in: .legacyFile), "test", only: listed)
}
check(fileCount("b") == 0 && fileCount("c") == 1, "only the listed item is deleted")

attempt("file store operations") {
  try file.set("x", "1")
  try file.set("x", "2")
  check(try file.get("x") == "2", "file store: update")
  check(fileCount("x") == 1, "file store: one item after update")
  try file.set("p:1", "a")
  try file.set("p:2", "b")
  check(try file.readAll(prefix: "p:") == ["p:1": "a", "p:2": "b"], "file store: readAll prefix")
  try file.deleteAll(prefix: "p:")
  check(try file.readAll(prefix: "p:").isEmpty, "file store: deleteAll prefix")
  check(try file.get("x") == "2", "file store: deleteAll prefix keeps other keys")
  try file.delete("x")
  check(try file.get("x") == nil, "file store: delete")
  try file.deleteAll(prefix: nil)
  check(fileCount(nil) == 0, "file store: deleteAll")
}

// MARK: Migration (needs the data-protection keychain)

var dataProtectionAvailable = true
do {
  try dataProtection.set("availability-check", "x")
  try dataProtection.delete("availability-check")
} catch {
  dataProtectionAvailable = false
  print("skip migration tests: no data-protection keychain in this build (\(error))")
}

if dataProtectionAvailable {
  attempt("migration") {
    check(add1x("m", "from 1.x") == errSecSuccess, "1.x add m")
    check(try dataProtection.get("m") == "from 1.x", "first read returns the 1.x value")
    check(dataProtectionCount("m") == 1, "the value is in the data-protection keychain")
    check(fileCount("m") == 0, "the 1.x item is gone from the file keychain")
    check(try dataProtection.get("m") == "from 1.x", "second read returns the value")

    check(add1x("n", "readAll") == errSecSuccess, "1.x add n")
    check(try dataProtection.readAll(prefix: "n") == ["n": "readAll"], "readAll migrates")
    check(dataProtectionCount("n") == 1 && fileCount("n") == 0, "readAll moved the item")
    check(try dataProtection.get("n") == "readAll", "read after readAll")

    try dataProtection.deleteAll(prefix: nil)
    check(dataProtectionCount("m") == 0 && fileCount(nil) == 0, "deleteAll clears both")
  }
}

// MARK: Clean-up

try? file.deleteAll(prefix: nil)
if dataProtectionAvailable { try? dataProtection.deleteAll(prefix: nil) }

print(failures == 0 ? "All Swift keychain tests passed." : "\(failures) Swift keychain test(s) failed.")
exit(failures == 0 ? 0 : 1)
