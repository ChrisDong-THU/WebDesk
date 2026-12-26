import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

enum StartupMode { off, window, tray }

typedef StartupAction = Future<StartupMode> Function(StartupMode? request);

class StartupError implements Exception {
  const StartupError(this.message);
  final String message;
}

// Query the installed helper on demand. A second preference in JSON could
// become stale when the user disables the task outside WebDesk.
Future<StartupMode> windowsStartup(StartupMode? request) async {
  final helper = p.join(
    p.dirname(Platform.resolvedExecutable),
    'native',
    'WebDeskNative.exe',
  );
  final result = await Process.run(helper, [
    '--startup',
    request?.name ?? 'query',
  ]).timeout(const Duration(seconds: 12));
  switch (result.exitCode) {
    case 0:
      final actual = StartupMode.values.byName(
        (result.stdout as String).trim(),
      );
      if (request == null || actual == request) return actual;
      throw const StartupError('Windows 未确认更改，请重新读取。');
    case 3:
      throw const StartupError('请从安装目录打开 WebDesk 后设置自启动。');
    case 4:
      throw const StartupError('请使用当前登录的管理员账户设置自启动。');
    case 5:
      throw const StartupError('启动项与当前安装不符，请检查 Windows 任务计划程序。');
    default:
      throw const StartupError('无法访问 Windows 任务计划程序，请检查服务状态和权限。');
  }
}
