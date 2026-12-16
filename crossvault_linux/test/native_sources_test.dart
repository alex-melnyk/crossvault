// Checks on the native sources, run on every platform.
//
// fss_json.h is shared by crossvault_linux and crossvault_windows.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fss_json.h is the same in crossvault_windows', () {
    final windows = File('../crossvault_windows/windows/fss_json.h');
    if (!windows.existsSync()) {
      markTestSkipped('crossvault_windows is not next to this package.');
      return;
    }
    expect(
      File('linux/fss_json.h').readAsStringSync().replaceAll('\r\n', '\n'),
      windows.readAsStringSync().replaceAll('\r\n', '\n'),
    );
  });
}
