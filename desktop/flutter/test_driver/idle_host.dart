import 'dart:async';
import 'dart:io';

import 'package:webdesk/session/host_preferences.dart';
import 'package:webdesk/standby.dart';

// A local-only client of the same standby and worker lifecycle as production.
class _TestHost extends Standby {
  _TestHost(this.url)
    : super(
        ensureDesktop: () async {},
        preferences: HostPreferences(file: File('idle-test.json')),
      );
  final String url;
  bool first = true;
  @override
  Future<void> show({bool settings = false}) async {
    if (first) {
      first = false;
      address = url;
      await host.enable(url, persist: false);
    }
    await super.show(settings: settings);
  }
}

Future<void> main(List<String> args) async {
  final port = int.parse(Platform.environment['WEBDESK_TEST_PORT']!);
  try {
    await _TestHost(
      'http://127.0.0.1:$port',
    ).run(openSettings: args.contains('--settings'));
  } catch (error, stack) {
    File('failure.log').writeAsStringSync('$error\n$stack');
    exit(1);
  }
}
