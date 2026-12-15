import Flutter
import UIKit

/// iOS entry point of crossvault. The keychain work is in
/// CrossvaultKeychain.swift, shared with crossvault_macos.
public class CrossvaultIosPlugin: NSObject, FlutterPlugin {
  private let handler = CrossvaultMethodHandler()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: CrossvaultChannel.name, binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(CrossvaultIosPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    handler.handle(call, result: result)
  }
}
