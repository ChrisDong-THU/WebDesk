import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'native/desktop_bridge.dart';
import 'protocol/quality.dart';
import 'session/host_controller.dart';
import 'session/host_preferences.dart';
import 'session/host_session.dart';

// Standalone Dart AOT. No Flutter imports, listening port or persisted "enabled"
// switch. Only the tray can request a window, only the server can start media.
Future<void> main(List<String> args) =>
    Standby().run(openSettings: args.contains('--settings'));

class Standby {
  Standby({this.ensureDesktop = DesktopBridge.ensure, this.preferences});
  final Future<void> Function() ensureDesktop;
  final HostPreferences? preferences;
  late final HostController host;
  String address = '';
  bool _visible = false, _quitting = false, _tray = true;
  int _showId = 0;
  List<int>? _placement;
  Timer? _idle;
  _Media? _media;
  _Worker? _worker;
  Future<_Worker>? _opening;
  Future<void>? _retiring;

  Future<void> run({bool openSettings = false}) async {
    final first = await _open();
    host = HostController(
      preferences:
          preferences ?? HostPreferences(file: File(first.preferences)),
      ensureDesktop: ensureDesktop,
      holdAwake: (enabled) async => _worker?.send('awake', {'value': enabled}),
      createSession:
          ({
            required id,
            required quality,
            required signal,
            required onReady,
            required onError,
            diagnostic,
          }) => _Media(this, id, quality, signal, onReady, onError),
    );
    await host.load();
    address = host.server;
    host.onChanged = _publish;
    await show(settings: openSettings);
    // Native tray commands are individual bytes, not a polling heartbeat.
    await for (final bytes in stdin) {
      for (final byte in bytes) {
        switch (String.fromCharCode(byte)) {
          case 'S':
            _requestShow();
          case 'G':
            _requestShow(settings: true);
          case 'Q':
            await quit();
          case 'P':
            unawaited(host.suspend());
          case 'R':
            host.resume();
          case 'F':
            _tray = false;
            _requestShow();
          case 'T':
            _tray = true;
            _publish();
        }
      }
    }
    await quit();
  }

  void _requestShow({bool settings = false}) {
    unawaited(
      show(settings: settings).catchError((Object error) {
        // Keep listening if Windows could not start a window. The next click
        // retries, and the tray can still stop the host.
        _visible = false;
        host.error = error.toString();
      }),
    );
  }

  Future<void> show({bool settings = false}) async {
    if (_quitting) return;
    _visible = true;
    _idle?.cancel();
    final id = ++_showId;
    final worker = await _open();
    if (_quitting || !_visible || id != _showId) return;
    _publish();
    worker.send('show', {
      'id': id,
      'address': address,
      'placement': _placement,
      'settings': settings,
    });
  }

  void _publish() {
    if (!_visible || _quitting) return;
    _worker?.send('state', {
      'enabled': host.enabled,
      'busy': host.busy,
      'connected': host.connected,
      'connecting': host.connectingBrowser,
      'device': host.device,
      'password': host.password,
      'error': _tray ? host.error : '托盘不可用，关闭窗口将退出 WebDesk',
    });
  }

  Future<_Worker> _open() {
    _idle?.cancel();
    return _opening ??= _launch().whenComplete(() {
      _opening = null;
      // Cancellation can race Process.start, before _worker is assigned.
      _releaseWhenIdle();
    });
  }

  Future<_Worker> _launch() async {
    await _retiring;
    if (_worker != null) return _worker!;
    final process = await Process.start(
      p.join(p.dirname(Platform.resolvedExecutable), 'WebDesk.exe'),
      ['--flutter-worker'],
    );
    final worker = _worker = _Worker(process);
    process.stderr.drain<void>();
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          // Plugins may also log to stdout. Never interpret their diagnostics
          // as host actions.
          if (!line.startsWith(worker.prefix)) {
            if (line.contains('Dart VM service is listening on')) {
              stdout.writeln(line);
            }
            return;
          }
          final Map message;
          try {
            message = jsonDecode(line.substring(worker.prefix.length)) as Map;
          } on FormatException {
            process.kill();
            return;
          }
          if (message['op'] == 'ready') {
            worker.ready.complete(message['preferences'] as String);
          } else if (_worker == worker) {
            _receive(message);
          }
        }, onError: (Object _) => process.kill());
    process.stdin.done.catchError((Object _) {
      process.kill();
    });
    process.exitCode.then((_) {
      if (!worker.ready.isCompleted) {
        worker.ready.completeError(StateError('无法启动 WebDesk 窗口'));
      }
      if (_worker != worker) return;
      _worker = null;
      _media?.lost();
      if (_visible && !_quitting && _opening == null) {
        // Keep the tray reachable after an unexpected media process exit.
        _visible = false;
        host.error = '窗口已意外关闭，请重新连接';
      }
    });
    worker.send('init', {'prefix': worker.prefix});
    worker.preferences = await worker.ready.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        process.kill();
        throw TimeoutException('启动 WebDesk 窗口超时');
      },
    );
    return worker;
  }

  void _receive(Map message) {
    switch (message['op']) {
      case 'hidden':
        if (message['id'] != _showId) return;
        address = message['address'] as String;
        _placement = (message['placement'] as List?)?.cast<int>();
        _visible = false;
        if (!_tray) {
          unawaited(quit());
        } else {
          _releaseWhenIdle();
        }
      case 'enable':
      case 'disable':
        if (!_visible || _quitting || host.busy) return;
        if (host.enabled == (message['op'] == 'enable')) return;
        address = message['address'] as String;
        unawaited(host.enabled ? host.disable() : host.enable(address));
      case 'regenerate':
        if (_visible && !_quitting) unawaited(host.regenerate());
      default:
        if (message['id'] == _media?.id) _media?.receiveReply(message);
    }
  }

  void _releaseWhenIdle() {
    if (_visible || _media != null || _opening != null || _quitting) return;
    _idle?.cancel();
    // Coalesce a quick reopen or reconnect without keeping WebRTC around.
    _idle = Timer(const Duration(seconds: 2), () {
      if (!_visible && _media == null && _opening == null && !_quitting) {
        unawaited(_retire());
      }
    });
  }

  Future<void> _retire() async {
    final worker = _worker;
    if (worker == null) {
      await _retiring;
      return;
    }
    _worker = null;
    await (_retiring = worker.stop());
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    _idle?.cancel();
    try {
      await host.disable();
      await _opening;
      await _retire();
    } finally {
      exit(0);
    }
  }
}

class _Worker {
  _Worker(this.process);
  final Process process;
  // Random framing prevents ordinary stdout (including plugin output) from
  // being treated as a control message. The pipe is private to this child.
  final String prefix = '@${HostCredentials.generate().password}:';
  final ready = Completer<String>();
  late final String preferences;
  void send(String op, [Map data = const {}]) {
    process.stdin.add(utf8.encode('${jsonEncode({'op': op, ...data})}\n'));
  }

  Future<void> stop() async {
    send('exit');
    await process.exitCode.timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        process.kill();
        return process.exitCode;
      },
    );
  }
}

/// One proxy per authenticated session. HostController queues ICE until start
/// completes and waits for close before granting ownership to another proxy.
class _Media implements HostSession {
  _Media(
    this.app,
    this.id,
    this.quality,
    this.signal,
    this.onReady,
    this.onError,
  );
  final Standby app;
  @override
  final String id;
  final Quality quality;
  final void Function(String, Map<String, dynamic>) signal;
  final void Function() onReady;
  final void Function(Object) onError;
  final _started = Completer<void>();
  final _closed = Completer<void>();
  String? _closeError;
  bool _sent = false, _closing = false;

  @override
  Future<void> start(List<dynamic> ice) async {
    app._media = this;
    final worker = await app._open();
    if (_closing) return;
    _sent = true;
    worker.send('start', {'id': id, 'quality': quality.toMap(), 'ice': ice});
    await _started.future;
  }

  @override
  Future<void> receive(Map data) async {
    if (!_closing) app._worker?.send('signal', {'id': id, 'data': data});
  }

  void receiveReply(Map message) {
    if (message['op'] == 'closed') {
      _closeError = message['error'] as String?;
      if (!_closed.isCompleted) _closed.complete();
      return;
    }
    if (_closing) return;
    switch (message['op']) {
      case 'started':
        if (!_started.isCompleted) _started.complete();
      case 'signal':
        signal(
          message['type'] as String,
          Map<String, dynamic>.from(message['data'] as Map),
        );
      case 'connected':
        onReady();
      case 'error':
        onError(message['error'] as String);
    }
  }

  void lost() {
    if (!_closed.isCompleted) _closed.complete();
    if (!_closing) onError('媒体进程已退出');
  }

  @override
  Future<void> close() async {
    _closing = true;
    if (!_started.isCompleted) _started.complete();
    if (app._media != this) return;
    try {
      if (_sent && !_closed.isCompleted) {
        app._worker?.send('close', {'id': id});
        await _closed.future.timeout(
          const Duration(seconds: 12),
          onTimeout: () async {
            await app._retire();
            if (app._visible) app._requestShow();
          },
        );
        if (_closeError != null) throw StateError(_closeError!);
      }
    } finally {
      app._media = null;
      app._releaseWhenIdle();
    }
  }
}
