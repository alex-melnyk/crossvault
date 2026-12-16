// Checks on the Swift sources, run on every platform.
//
// CrossvaultKeychain.swift is shared by crossvault_ios and crossvault_macos
// and must stay identical in both packages. Its channel strings must match
// the Dart contract.

import 'dart:io';

import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

final macosSource = File('macos/Classes/CrossvaultKeychain.swift');
final iosSource =
    File('../crossvault_ios/ios/Classes/CrossvaultKeychain.swift');
final fssSource = File('macos/Classes/FssKeychain.swift');

void main() {
  test('CrossvaultKeychain.swift is the same in crossvault_ios', () {
    if (!iosSource.existsSync()) {
      markTestSkipped('crossvault_ios is not next to this package.');
      return;
    }
    expect(
      iosSource.readAsStringSync().replaceAll('\r\n', '\n'),
      macosSource.readAsStringSync().replaceAll('\r\n', '\n'),
    );
  });

  test('Swift channel strings match CrossvaultChannel', () {
    final source = macosSource.readAsStringSync();
    final strings = {
      for (final m
          in RegExp(r'static let (\w+) = "([^"]*)"\r?$', multiLine: true)
              .allMatches(source))
        m.group(1)!: m.group(2)!,
    };
    expect(strings, {
      'name': CrossvaultChannel.name,
      'existsKey': CrossvaultChannel.existsKey,
      'getValue': CrossvaultChannel.getValue,
      'setValue': CrossvaultChannel.setValue,
      'deleteValue': CrossvaultChannel.deleteValue,
      'readAll': CrossvaultChannel.readAll,
      'deleteAll': CrossvaultChannel.deleteAll,
      'authenticationAvailability':
          CrossvaultChannel.authenticationAvailability,
      'argKey': CrossvaultChannel.argKey,
      'argValue': CrossvaultChannel.argValue,
      'argKeyPrefix': CrossvaultChannel.argKeyPrefix,
      'argService': CrossvaultChannel.argService,
      'argAccessGroup': CrossvaultChannel.argAccessGroup,
      'argAccessibility': CrossvaultChannel.argAccessibility,
      'argSynchronizable': CrossvaultChannel.argSynchronizable,
      'argUseDataProtectionKeychain':
          CrossvaultChannel.argUseDataProtectionKeychain,
      'argRequireAuthentication': CrossvaultChannel.argRequireAuthentication,
      'argPromptReason': CrossvaultChannel.argPromptReason,
      'argPromptCancel': CrossvaultChannel.argPromptCancel,
      'argMigrateFromFileKeychain':
          CrossvaultChannel.argMigrateFromFileKeychain,
      'detailNativeStatus': CrossvaultChannel.detailNativeStatus,
      'detailNativeType': CrossvaultChannel.detailNativeType,
      'detailUnreadableKeys': CrossvaultChannel.detailUnreadableKeys,
      'defaultService': MacOSOptions.defaultService,
      'defaultPromptReason': AuthenticationPrompt.defaultReason,
      'defaultPromptCancel': AuthenticationPrompt.defaultCancelLabel,
    });
  });

  test('FssKeychain.swift is the same in crossvault_ios', () {
    final ios = File('../crossvault_ios/ios/Classes/FssKeychain.swift');
    if (!ios.existsSync()) {
      markTestSkipped('crossvault_ios is not next to this package.');
      return;
    }
    expect(
      ios.readAsStringSync().replaceAll('\r\n', '\n'),
      fssSource.readAsStringSync().replaceAll('\r\n', '\n'),
    );
  });

  test('FssKeychain.swift strings match FlutterSecureStorageChannel', () {
    final source = fssSource.readAsStringSync();
    final strings = {
      for (final m
          in RegExp(r'static let (\w+) = "([^"]*)"\r?$', multiLine: true)
              .allMatches(source))
        m.group(1)!: m.group(2)!,
    };
    expect(strings, {
      'readAll': FlutterSecureStorageChannel.readAll,
      'delete': FlutterSecureStorageChannel.delete,
      'argAccountName': FlutterSecureStorageChannel.argAccountName,
      'argGroupId': FlutterSecureStorageChannel.argGroupId,
      'argKeys': FlutterSecureStorageChannel.argKeys,
      'resultValues': FlutterSecureStorageChannel.resultValues,
      'resultFailures': FlutterSecureStorageChannel.resultFailures,
      'failureCode': FlutterSecureStorageChannel.failureCode,
      'failureMessage': FlutterSecureStorageChannel.failureMessage,
      'defaultAccountName': FlutterSecureStorageSource.defaultAccountName,
      'wrappedKeyPrefix': 'fss.wrapped.',
    });
  });

  test('Swift error codes match CrossvaultErrorCode', () {
    final source = macosSource.readAsStringSync();
    final body = RegExp(
      r'enum CrossvaultErrorCode: String \{([^}]*)\}',
    ).firstMatch(source)!.group(1)!;
    final cases =
        RegExp(r'case (\w+)').allMatches(body).map((m) => m.group(1)).toList();
    expect(cases, CrossvaultErrorCode.values.map((c) => c.name).toList());
  });

  test('Swift accessibility names match the Dart enums', () {
    final source = macosSource.readAsStringSync();
    final body = RegExp(
      r'static func accessible\(named name: String\)[\s\S]*?default:',
    ).firstMatch(source)!.group(0)!;
    final names =
        RegExp(r'case "(\w+)"').allMatches(body).map((m) => m.group(1)).toSet();
    expect(names, IOSAccessibility.values.map((v) => v.name).toSet());
    expect(names, MacOSAccessibility.values.map((v) => v.name).toSet());
  });

  test('Swift authentication names match the Dart enums', () {
    final source = macosSource.readAsStringSync();
    List<String?> casesOf(String name) {
      final body = RegExp('enum $name: String \\{([^}]*)\\}')
          .firstMatch(source)!
          .group(1)!;
      return RegExp(r'case (\w+)')
          .allMatches(body)
          .map((m) => m.group(1))
          .toList();
    }

    expect(
      casesOf('AuthenticationRequirement'),
      CrossvaultAuthentication.values.map((v) => v.name).toList(),
    );
    expect(
      casesOf('AuthenticationAvailability'),
      AuthenticationAvailability.values.map((v) => v.name).toList(),
    );
  });
}
