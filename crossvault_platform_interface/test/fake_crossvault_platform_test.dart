import 'package:crossvault_platform_interface/testing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late FakeCrossvaultPlatform fake;

  setUp(() => fake = FakeCrossvaultPlatform(initialValues: {'a': '1'}));

  test('basic operations', () async {
    expect(await fake.getValue('a'), '1');
    expect(await fake.existsKey('b'), isFalse);
    await fake.setValue('b', '');
    expect(await fake.existsKey('b'), isTrue);
    expect(await fake.getValue('b'), '');
    await fake.deleteValue('b');
    await fake.deleteValue('missing');
    expect(await fake.getValue('b'), isNull);
    expect(fake.calls.map((c) => c.method).first, 'getValue');
  });

  test('readAll and deleteAll honor the prefix', () async {
    await fake.setValue('x:1', 'a');
    await fake.setValue('x:2', 'b');
    await fake.setValue('y:1', 'c');
    expect(await fake.readAll(prefix: 'x:'), {'x:1': 'a', 'x:2': 'b'});
    await fake.deleteAll(prefix: 'x:');
    expect(await fake.readAll(), {'a': '1', 'y:1': 'c'});
    await fake.deleteAll();
    expect(await fake.readAll(), isEmpty);
  });

  test('stores are separated by options', () async {
    const a = AndroidOptions(sharedPreferencesName: 'a');
    const b = AndroidOptions(sharedPreferencesName: 'b');
    await fake.setValue('k', 'in a', options: a);
    await fake.setValue('k', 'in b', options: b);
    expect(await fake.getValue('k', options: a), 'in a');
    expect(await fake.getValue('k', options: b), 'in b');
    await fake.deleteAll(options: a);
    expect(await fake.getValue('k', options: b), 'in b');
  });

  test('web stores are separated by prefix', () async {
    await fake.setValue('k', 'web', options: const WebOptions(prefix: 'a'));
    expect(
      await fake.getValue('k', options: const WebOptions(prefix: 'a')),
      'web',
    );
    expect(await fake.getValue('k', options: const WebOptions()), isNull);
    expect(await fake.getValue('k', options: const WindowsOptions(prefix: 'a')),
        isNull);
  });

  test('Linux stores are separated by prefix and collection', () async {
    const app = LinuxOptions(prefix: 'app');
    const session = LinuxOptions(prefix: 'app', collection: 'session');
    await fake.setValue('k', 'default', options: app);
    await fake.setValue('k', 'session', options: session);
    expect(await fake.getValue('k', options: app), 'default');
    expect(await fake.getValue('k', options: session), 'session');
    expect(await fake.getValue('k', options: const LinuxOptions()), isNull);
    await fake.deleteAll(options: app);
    expect(await fake.getValue('k', options: session), 'session');
  });

  test('validates Linux options', () async {
    await expectLater(
      fake.setValue('k', 'v', options: const LinuxOptions(prefix: 'a b')),
      throwsA(isA<CrossvaultException>()),
    );
  });

  test('failNext throws once', () async {
    fake.failNext(const CrossvaultException(CrossvaultErrorCode.deviceLocked));
    await expectLater(fake.getValue('a'), throwsA(isA<CrossvaultException>()));
    expect(await fake.getValue('a'), '1');
  });

  test('validates arguments', () async {
    await expectLater(
        fake.setValue('', 'v'), throwsA(isA<CrossvaultException>()));
  });
}
