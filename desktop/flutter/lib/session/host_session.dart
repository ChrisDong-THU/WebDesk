import '../protocol/quality.dart';

/// Shared contract for the resident signaling host and the media worker.
abstract interface class HostSession {
  String get id;
  Future<void> start(List<dynamic> ice);
  Future<void> receive(Map data);
  Future<void> close();
}

typedef SessionFactory =
    HostSession Function({
      required String id,
      required Quality quality,
      required void Function(String, Map<String, dynamic>) signal,
      required void Function() onReady,
      required void Function(Object) onError,
      void Function(String)? diagnostic,
    });
