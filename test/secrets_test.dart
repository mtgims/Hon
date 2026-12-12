import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/secrets.dart';

/// A keyring in memory; [readFails] stands for one that is locked or broken when Hon starts.
class Keyring implements FlutterSecureStorage {
  final Map<String, String> values;
  final bool readFails;
  Keyring(this.values, {this.readFails = false});

  @override
  dynamic noSuchMethod(Invocation i) {
    final a = i.namedArguments;
    switch (i.memberName) {
      case #readAll:
        return readFails ? Future<Map<String, String>>.error(PlatformException(code: 'locked')) : Future.value({...values});
      case #write:
        values[a[#key] as String] = a[#value] as String;
        return Future<void>.value();
      case #delete:
        values.remove(a[#key]);
        return Future<void>.value();
    }
    return super.noSuchMethod(i);
  }
}

void main() {
  Future<bool> there() async => true;

  test('a keyring Hon couldn\'t read is never written over, and Hon says so', () async {
    final k = Keyring({'ext.a.cookies': 'signed in'}, readFails: true);
    final s = Secrets(k, there);
    await s.load();
    expect(s.problem, isNotNull);
    await s.set('ext.a.cookies', '');
    await s.set('ext.b.cookies', 'new');
    expect(k.values, {'ext.a.cookies': 'signed in'});
    expect(s['ext.b.cookies'], 'new', reason: 'kept for this run');
  });

  test('a working keyring keeps what is set and says nothing', () async {
    final k = Keyring({'ext.a.cookies': 'signed in'});
    final s = Secrets(k, there);
    await s.load();
    expect(s['ext.a.cookies'], 'signed in');
    await s.set('ext.b.cookies', 'new');
    expect(k.values, {'ext.a.cookies': 'signed in', 'ext.b.cookies': 'new'});
    expect(s.problem, isNull);
  });

  test('without a keyring service Hon says sign-ins last until it closes', () async {
    final s = Secrets(Keyring({}), () async => false);
    await s.load();
    expect(s.problem, isNotNull);
  });
}
