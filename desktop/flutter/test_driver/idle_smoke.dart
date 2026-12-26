// The signaling fixture echoes the offer back to a second local peer.
// No screen, credentials, native input or installed service are used.
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:webdesk/main.dart' show FlutterWorker;
import 'package:webdesk/native/startup.dart';
import 'package:webdesk/session/host_session.dart';
import 'package:webdesk/session/peer_connection.dart';

Future<void> main() => FlutterWorker(
  ({
    required id,
    required quality,
    required signal,
    required onReady,
    required onError,
    diagnostic,
  }) => _Probe(id, signal, onReady),
  startup: (request) async {
    final bundle = File(Platform.resolvedExecutable).parent;
    await File('${bundle.path}/settings-opened').writeAsString('ok');
    return StartupMode.off;
  },
).run();

class _Probe implements HostSession {
  _Probe(this.id, this.signal, this.ready);
  @override
  final String id;
  final void Function(String, Map<String, dynamic>) signal;
  final void Function() ready;
  RTCPeerConnection? host, receiver;
  RTCDataChannel? channel, remote;
  Future<void>? starting, answering;
  final candidates = <RTCIceCandidate>[];

  @override
  Future<void> start(List<dynamic> ice) => starting = _start();

  Future<void> _start() async {
    final pc = host = await createPeerConnection({'iceServers': []});
    final other = receiver = await createPeerConnection({'iceServers': []});
    // The native open event can arrive before the remote listener is attached.
    // Send one probe only after both sides are ready, in either event order.
    var sent = false;
    void sendProbe() {
      if (sent ||
          remote == null ||
          channel?.state != RTCDataChannelState.RTCDataChannelOpen) {
        return;
      }
      sent = true;
      channel!.send(RTCDataChannelMessage(id));
    }

    other.onDataChannel = (incoming) {
      remote = incoming;
      incoming.onMessage = (message) {
        if (message.text == id) ready();
      };
      sendProbe();
    };
    pc.onIceCandidate = candidates.add;
    channel = await pc.createDataChannel('probe', RTCDataChannelInit());
    channel!.onDataChannelState = (_) => sendProbe();
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    signal('nativeWebRtcOffer', {'sdp': offer.sdp, 'negotiationId': 1});
  }

  @override
  Future<void> receive(Map data) => answering = _answer(data);

  Future<void> _answer(Map data) async {
    final pc = host!, other = receiver!;
    final answerCandidates = <RTCIceCandidate>[];
    other.onIceCandidate = answerCandidates.add;
    await other.setRemoteDescription(
      RTCSessionDescription(data['data']['offer'] as String, 'offer'),
    );
    pc.onIceCandidate = other.addCandidate;
    for (final candidate in candidates) {
      await other.addCandidate(candidate);
    }
    final answer = await other.createAnswer();
    await other.setLocalDescription(answer);
    await pc.setRemoteDescription(answer);
    other.onIceCandidate = pc.addCandidate;
    for (final candidate in answerCandidates) {
      await pc.addCandidate(candidate);
    }
  }

  @override
  Future<void> close() async {
    await starting;
    await answering;
    await remote?.close();
    await channel?.close();
    await closePeerConnection(host);
    await closePeerConnection(receiver);
  }
}
