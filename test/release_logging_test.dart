import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tibaneapp/utils/log.dart';

void main() {
  test('release builds drop debugPrint output', () {
    final original = debugPrint;
    addTearDown(() => debugPrint = original);
    final printed = <String?>[];
    debugPrint = (message, {wrapWidth}) => printed.add(message);

    silenceDebugLogsInRelease(release: false);
    debugPrint('debug build');
    expect(printed, ['debug build']);

    silenceDebugLogsInRelease(release: true);
    debugPrint('wallet wlt-A failed for 0x1111');
    expect(printed, ['debug build']);
  });
}
