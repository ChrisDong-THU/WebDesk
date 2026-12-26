# WebDesk Windows

Flutter Windows host with native WebRTC.

- [Development and installer build](../../docs/development.md)
- [Architecture and upstream boundaries](../../docs/development.md#架构与来源)
- [Security policy](../../SECURITY.md)

The Windows tray starts the resident Dart AOT host (`lib/standby.dart`). It starts the Flutter UI and WebRTC worker (`lib/main.dart`) on demand. Optional sign-in uses a separate ordinary-user tray (`WebDeskLogin.exe`) until the regular client takes over. Ship all three executables together. `test_driver/` entrypoints are for explicit local integration tests and must never be packaged. SDK and plugin revisions are pinned in `native/flutter/dependencies.json` at the repository root.
