import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webdesk/native/startup.dart';
import 'package:webdesk/ui/host_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const captureKey = ValueKey('capture');
  final export = Platform.environment['WEBDESK_UI_EXPORT'];

  setUpAll(() async {
    // Optional screenshots use installed Windows fonts, not Flutter's test font.
    if (export == null) return;
    for (final font in {
      'Segoe UI': 'segoeui.ttf',
      'Microsoft YaHei': 'msyh.ttc',
      'Consolas': 'consola.ttf',
    }.entries) {
      final bytes = await File(
        '${Platform.environment['SystemRoot']}/Fonts/${font.value}',
      ).readAsBytes();
      await (FontLoader(
        font.key,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
  });

  Future<void> show(
    WidgetTester tester, {
    bool enabled = false,
    bool busy = false,
    bool connected = false,
    bool connecting = false,
    String error = '',
    Size size = const Size(860, 620),
    VoidCallback? toggle,
    Future<void> Function()? copy,
    VoidCallback? regenerate,
    StartupAction? startup,
    TextEditingController? address,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller =
        address ?? TextEditingController(text: 'https://120.55.241.162');
    if (address == null) addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: hostTheme(),
        builder: (context, child) =>
            RepaintBoundary(key: captureKey, child: child),
        home: Builder(
          builder: (context) => HostView(
            address: controller,
            enabled: enabled,
            busy: busy,
            connected: connected,
            connectingBrowser: connecting,
            device: '123456789',
            password: 'DemoOnly123456789',
            error: error,
            onToggle: toggle ?? () {},
            onCopy: copy ?? () async {},
            onRegenerate: regenerate ?? () {},
            onSettings: () => showHostSettings(
              context,
              startup ?? (request) async => request ?? StartupMode.off,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  }

  Future<void> screenshot(WidgetTester tester, String name) async {
    if (export == null) return;
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(captureKey),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$export/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  testWidgets('disabled layout floats the address label on focus', (
    tester,
  ) async {
    final address = TextEditingController();
    addTearDown(address.dispose);
    var toggles = 0;
    await show(tester, address: address, toggle: () => toggles++);
    expect(find.text('未开启'), findsOneWidget);
    expect(find.text('Windows 被控端'), findsNothing);
    expect(find.text('开启远程控制'), findsNothing);
    final before = tester.getTopLeft(find.text('服务地址')).dy;
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getTopLeft(find.text('服务地址')).dy, lessThan(before));
    await tester.enterText(find.byType(TextField), 'http://127.0.0.1:4300');
    await tester.tap(find.byTooltip('开启远程控制'));
    expect(toggles, 1);
    expect(tester.getSize(find.byKey(const ValueKey('host-card'))).width, 380);
  });

  testWidgets('startup row and switch share one mouse target', (tester) async {
    final requests = <StartupMode?>[];
    await show(
      tester,
      startup: (request) async {
        requests.add(request);
        return request ?? StartupMode.off;
      },
    );
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    final strategy = FocusManager.instance.highlightStrategy;
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = strategy);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    Future<void> hover(Finder target, String name) async {
      await mouse.moveTo(tester.getCenter(target));
      await tester.pumpAndSettle();
      await screenshot(tester, name);
    }

    final screen = find.byKey(captureKey);
    ui.Image frame() {
      final image = tester
          .renderObject<RenderRepaintBoundary>(screen)
          .toImageSync();
      addTearDown(image.dispose);
      return image;
    }

    final toggle = find.byType(Switch).first;
    final rest = frame();
    await screenshot(tester, 'settings-rest');
    await hover(find.byType(Switch).last, 'settings-disabled-hover');
    await expectLater(screen, matchesReferenceImage(rest));
    await hover(find.text('开机自启动'), 'settings-label');
    final off = frame();
    await hover(toggle, 'settings-hover');
    await expectLater(screen, matchesReferenceImage(off));
    final center = tester.getCenter(toggle);
    await mouse.down(center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    await screenshot(tester, 'settings-press');
    await mouse.up();
    await tester.pumpAndSettle();
    await screenshot(tester, 'settings-on-hover');
    final on = frame();
    await hover(find.text('开机自启动'), 'settings-on-label');
    await expectLater(screen, matchesReferenceImage(on));
    expect(requests, [null, StartupMode.tray]);

    await tester.drag(toggle, const Offset(-40, 0));
    await tester.pumpAndSettle();
    expect(requests, [null, StartupMode.tray, StartupMode.off]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('each setting has one tab stop and a stable switch label', (
    tester,
  ) async {
    final pending = Completer<StartupMode>();
    final requests = <StartupMode?>[];
    await show(
      tester,
      startup: (request) async {
        requests.add(request);
        if (request == StartupMode.tray) return pending.future;
        return request ?? StartupMode.off;
      },
    );
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    final startup = find.text('开机自启动');
    final tray = find.text('自启动时收起到托盘');
    expect(
      tester.getSemantics(tray),
      isSemantics(label: '自启动时收起到托盘', isEnabled: false, hasTapAction: false),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab); // Close
    await tester.sendKeyEvent(LogicalKeyboardKey.tab); // Startup
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(startup),
      isSemantics(
        label: '开机自启动',
        isFocused: true,
        isToggled: false,
        hasTapAction: true,
      ),
    );
    await screenshot(tester, 'settings-focus');
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(requests, [null, StartupMode.tray]);
    pending.complete(StartupMode.tray);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(startup),
      isSemantics(label: '开机自启动', isFocused: true, isToggled: true),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(tray),
      isSemantics(label: '自启动时收起到托盘', isFocused: true, isToggled: true),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(requests, [null, StartupMode.tray, StartupMode.window]);
    expect(tester.getSemantics(tray), isSemantics(isToggled: false));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('settings read Windows state and update only the startup mode', (
    tester,
  ) async {
    var mode = StartupMode.off;
    final requests = <StartupMode?>[];
    await show(
      tester,
      enabled: true,
      connected: true,
      toggle: () => fail('remote toggled'),
      startup: (request) async {
        requests.add(request);
        return mode = request ?? mode;
      },
    );
    expect(requests, isEmpty);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(requests, [null]);
    final labels = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(Text),
    );
    expect(tester.widgetList<Text>(labels).map((text) => text.data), [
      '设置',
      '开机自启动',
      '自启动时收起到托盘',
    ]);
    expect(tester.widget<Switch>(find.byType(Switch).last).onChanged, isNull);
    await screenshot(tester, 'settings-off');
    await tester.tap(find.text('开机自启动'));
    await tester.pumpAndSettle();
    expect(mode, StartupMode.tray);
    await tester.tap(find.text('自启动时收起到托盘'));
    await tester.pumpAndSettle();
    expect(mode, StartupMode.window);
    await tester.tap(find.text('自启动时收起到托盘'));
    await tester.pumpAndSettle();
    expect(mode, StartupMode.tray);
    await screenshot(tester, 'settings-tray');
    await tester.tap(find.byTooltip('关闭设置'));
    await tester.pumpAndSettle();
    expect(find.text('已连接'), findsOneWidget);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch).last).value, isTrue);
    await tester.tap(find.text('开机自启动'));
    await tester.pumpAndSettle();
    expect(mode, StartupMode.off);
    expect(requests, [
      null,
      StartupMode.tray,
      StartupMode.window,
      StartupMode.tray,
      null,
      StartupMode.off,
    ]);
    expect(tester.widget<Switch>(find.byType(Switch).last).value, isFalse);
  });

  testWidgets(
    'settings ignore repeat clicks and re-query after failed writes',
    (tester) async {
      final pending = Completer<StartupMode>();
      var writes = 0, reads = 0;
      await show(
        tester,
        size: const Size(600, 460),
        startup: (request) async {
          if (request == null) {
            reads++;
            return StartupMode.off;
          }
          writes++;
          return pending.future;
        },
      );
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开机自启动'));
      await tester.pump();
      await tester.tap(find.text('开机自启动'));
      await tester.pump();
      expect(writes, 1);
      expect(tester.widget<Switch>(find.byType(Switch).first).value, isFalse);
      pending.completeError(const StartupError('未能更新启动项'));
      await tester.pumpAndSettle();
      expect(find.text('未能更新启动项'), findsOneWidget);
      await screenshot(tester, 'settings-failed');
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(reads, 2);
      expect(find.text('重试'), findsNothing);
      expect(tester.widget<Switch>(find.byType(Switch).first).value, isFalse);
    },
  );

  testWidgets(
    'settings recover from unavailable scheduler without assuming off',
    (tester) async {
      var retry = false;
      await show(
        tester,
        startup: (request) async {
          expect(request, isNull);
          if (!retry) throw const StartupError('无法读取启动项');
          return StartupMode.window;
        },
      );
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      expect(find.byType(Switch), findsNothing);
      retry = true;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byType(Switch).first).value, isTrue);
      expect(tester.widget<Switch>(find.byType(Switch).last).value, isFalse);
    },
  );

  testWidgets(
    'browser status reflects media connection, not just host enablement',
    (tester) async {
      await show(tester);
      await screenshot(tester, 'disabled');
      await show(tester, enabled: true);
      expect(find.text('等待连接'), findsOneWidget);
      expect(find.text('已连接'), findsNothing);
      await screenshot(tester, 'waiting');
      await show(tester, enabled: true, busy: true, connecting: true);
      expect(find.text('正在连接'), findsOneWidget);
      await show(tester, enabled: true, connected: true);
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('等待连接'), findsNothing);
      await screenshot(tester, 'connected');
      await show(tester, enabled: true);
      expect(find.text('等待连接'), findsOneWidget);
    },
  );

  testWidgets('copy, stop and regenerate are separate actions in order', (
    tester,
  ) async {
    var copies = 0, stops = 0, regenerations = 0;
    await show(
      tester,
      enabled: true,
      copy: () async {
        copies++;
      },
      toggle: () => stops++,
      regenerate: () => regenerations++,
    );
    final password = find.descendant(
      of: find.byKey(const ValueKey('password-field')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(password).obscureText, isTrue);
    await tester.tap(find.byTooltip('显示密码'));
    await tester.pump();
    expect(tester.widget<EditableText>(password).obscureText, isFalse);
    await tester.tap(find.byTooltip('复制连接信息'));
    await tester.pump();
    expect(copies, 1);
    expect(find.byTooltip('已复制'), findsOneWidget);
    await tester.tap(find.byTooltip('停止远程控制'));
    expect(stops, 1);
    expect(
      tester.getCenter(find.byTooltip('重新生成设备代码和密码')).dx,
      greaterThan(tester.getCenter(find.byTooltip('停止远程控制')).dx),
    );
    await tester.tap(find.byTooltip('重新生成设备代码和密码'));
    expect(regenerations, 1);
    await show(tester);
    await show(tester, enabled: true);
    expect(tester.widget<EditableText>(password).obscureText, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'busy disables repeated start; errors fit and scroll at minimum window size',
    (tester) async {
      var toggles = 0;
      var regenerations = 0;
      await show(
        tester,
        busy: true,
        toggle: () => toggles++,
        regenerate: () => regenerations++,
      );
      await tester.tap(find.byTooltip('开启中'));
      expect(toggles, 0);
      await tester.tap(find.byTooltip('重新生成设备代码和密码'));
      expect(regenerations, 0);
      expect(find.text('连接服务中'), findsOneWidget);
      await show(
        tester,
        enabled: true,
        error: '无法连接服务器，正在重试',
        size: const Size(600, 460),
      );
      expect(find.text('连接异常'), findsOneWidget);
      await tester.ensureVisible(find.text('无法连接服务器，正在重试'));
      expect(tester.takeException(), isNull);
      await screenshot(tester, 'error-small');
    },
  );
}
