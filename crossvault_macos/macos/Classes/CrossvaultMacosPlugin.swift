import Cocoa
import FlutterMacOS

/// macOS entry point of crossvault. The keychain work is in
/// CrossvaultKeychain.swift, shared with crossvault_ios.
public class CrossvaultMacosPlugin: NSObject, FlutterPlugin {
  private let handler = CrossvaultMethodHandler()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: CrossvaultChannel.name, binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(CrossvaultMacosPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    handler.handle(call, result: result)
  }
}
