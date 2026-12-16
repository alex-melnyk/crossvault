// The few FlutterMacOS symbols CrossvaultKeychain.swift uses, so that the
// Swift tests build it without Flutter. See run_tests.sh.

import Foundation

class FlutterError: NSObject {
  let code: String
  let message: String?
  let details: Any?

  init(code: String, message: String?, details: Any?) {
    self.code = code
    self.message = message
    self.details = details
  }
}

class FlutterMethodCall: NSObject {
  let method: String
  let arguments: Any?

  init(method: String, arguments: Any?) {
    self.method = method
    self.arguments = arguments
  }
}

typealias FlutterResult = (Any?) -> Void

let FlutterMethodNotImplemented = NSObject()
