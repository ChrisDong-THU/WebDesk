import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'native/startup.dart';
import 'protocol/quality.dart';
import 'session/host_session.dart';
import 'session/remote_session.dart';
import 'ui/host_view.dart';

Future<void> main() => FlutterWorker(RemoteSession.new).run();

/// The native window starts hidden, including on the first frame. An incoming
/// session needs the plugins and message pump but no widget tree or focus.
class FlutterWorker with WindowListener {
  FlutterWorker(this.createSession, {this.startup = windowsStartup});
  final SessionFactory createSession;
  final StartupAction startup;
  static const lifecycle = MethodChannel('webdesk/lifecycle');
  final state = ValueNotifier<Map>({});
  final address = TextEditingController();
  final _navigator = GlobalKey<NavigatorState>();
  late String _prefix;
  int _showId = 0;
  Future<void>? _window;
  HostSession? _session;

  void _reply(String op, [Map data = const {}]) {
    // A native plugin diagnostic may have left a partial line on stdout.
    stdout.add(utf8.encode('\n$_prefix${jsonEncode({'op': op, ...data})}\n'));
  }

  Future<void> run() async {
    WidgetsFlutterBinding.ensureInitialized();
    await windowManager.ensureInitialized();
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    await for (final line
        in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
      final message = jsonDecode(line) as Map;
      final id = message['id'];
      switch (message['op']) {
        case 'init':
          _prefix = message['prefix'] as String;
          final directory = await getApplicationSupportDirectory();
          _reply('ready', {
            'preferences': p.join(directory.path, 'preferences.json'),
          });
        case 'state':
          state.value = message;
        case 'show':
          _showId = id as int;
          if (_window == null) {
            address.text = message['address'] as String;
            await (_window = _buildWindow());
            final placement = message['placement'];
            if (placement is List) {
              await lifecycle.invokeMethod<void>(
                'restorePlacement',
                Int32List.fromList(placement.cast<int>()),
              );
            }
          }
          if (await windowManager.isMinimized()) await windowManager.restore();
          await windowManager.show();
          await windowManager.focus();
          if (message['settings'] == true) _settings();
        case 'awake':
          await lifecycle.invokeMethod<void>('holdAwake', message['value']);
        case 'start':
          _start(message);
        case 'signal':
          final session = _session;
          if (session != null && id == session.id) {
            unawaited(
              session
                  .receive(message['data'] as Map)
                  .catchError((Object error) => _error(session.id, error)),
            );
          }
        case 'close':
          if (_session?.id == id) await _close();
        case 'exit':
          await _close();
          exit(0);
      }
    }
    await _close();
    exit(0);
  }

  void _error(String id, Object error) {
    if (_session?.id == id) {
      _reply('error', {'id': id, 'error': error.toString()});
    }
  }

  void _settings() {
    final navigator = _navigator.currentState;
    if (navigator == null || navigator.canPop()) return;
    unawaited(showHostSettings(navigator.overlay!.context, startup));
  }

  void _start(Map message) {
    final id = message['id'] as String;
    final session = _session = createSession(
      id: id,
      quality: Quality.fromMap(message['quality'] as Map),
      signal: (type, data) =>
          _reply('signal', {'id': id, 'type': type, 'data': data}),
      onReady: () => _reply('connected', {'id': id}),
      onError: (error) => _error(id, error),
    );
    unawaited(
      session
          .start(message['ice'] as List)
          .then((_) {
            if (_session == session) _reply('started', {'id': id});
          })
          .catchError((Object error) => _error(id, error)),
    );
  }

  Future<void> _close() async {
    final session = _session;
    if (session == null) return;
    _session = null;
    try {
      await session.close();
      _reply('closed', {'id': session.id});
    } catch (error) {
      _reply('closed', {'id': session.id, 'error': error.toString()});
    }
  }

  @override
  void onWindowClose() {
    unawaited(_hide(_showId));
  }

  Future<void> _hide(int id) async {
    final placement = await lifecycle.invokeMethod<Int32List>('placement');
    if (_showId != id) return;
    await windowManager.hide();
    _reply('hidden', {
      'id': id,
      'address': address.text,
      'placement': placement,
    });
  }

  Future<void> _buildWindow() async {
    // waitUntilReadyToShow requires a first frame.
    runApp(
      MaterialApp(
        title: 'WebDesk',
        navigatorKey: _navigator,
        debugShowCheckedModeBanner: false,
        theme: hostTheme(),
        home: ValueListenableBuilder(
          valueListenable: state,
          builder: (context, data, _) => HostView(
            address: address,
            enabled: data['enabled'] as bool,
            busy: data['busy'] as bool,
            connected: data['connected'] as bool,
            connectingBrowser: data['connecting'] as bool,
            device: data['device'] as String,
            password: data['password'] as String,
            error: data['error'] as String,
            onToggle: () => _reply(
              data['enabled'] == true ? 'disable' : 'enable',
              {'address': address.text},
            ),
            onRegenerate: () => _reply('regenerate'),
            onSettings: _settings,
            onCopy: () => Clipboard.setData(
              ClipboardData(
                text:
                    'WebDesk\n设备代码：${data['device']}\n连接密码：${data['password']}',
              ),
            ),
          ),
        ),
      ),
    );
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(860, 620),
        minimumSize: Size(600, 460),
        center: true,
        title: 'WebDesk',
        backgroundColor: background,
      ),
    );
    await WidgetsBinding.instance.endOfFrame;
  }
}
