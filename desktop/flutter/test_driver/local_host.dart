// Direct, in-process host for the original Flutter media integration driver.
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:webdesk/native/desktop_bridge.dart';
import 'package:webdesk/session/host_controller.dart';
import 'package:webdesk/session/host_preferences.dart';
import 'package:webdesk/session/remote_session.dart';

HostController localHost({
  void Function(String)? diagnostic,
  HostPreferences? preferences,
  Future<void> Function()? ensureDesktop,
}) {
  const lifecycle = MethodChannel('webdesk/lifecycle');
  final host = HostController(
    diagnostic: diagnostic,
    preferences:
        preferences ??
        HostPreferences(
          file: File(
            p.join(Directory.systemTemp.path, 'webdesk-driver-$pid.json'),
          ),
        ),
    ensureDesktop: ensureDesktop ?? DesktopBridge.ensure,
    createSession: RemoteSession.new,
    holdAwake: (enabled) => lifecycle.invokeMethod('holdAwake', enabled),
  );
  lifecycle.setMethodCallHandler((call) async {
    if (call.method == 'suspend') await host.suspend();
    if (call.method == 'resume') host.resume();
  });
  return host;
}
