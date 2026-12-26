// Loopback only. The test host creates a fresh random identity in memory.
import { createInterface } from 'node:readline';
import { io } from 'socket.io-client';
import { createSignalingServer } from '../../server/index.mjs';
import { DEFAULT_QUALITY } from '../../shared/protocol.mjs';

const server = createSignalingServer();
let identity, host, ready;
server.io.on('connection', (socket) => {
  socket.on('register-host', (data) => {
    host = socket;
    identity = data;
  });
  socket.on('session-ready', ({ sessionId }) => {
    if (socket === host) ready = sessionId;
  });
});
await new Promise((resolve) => server.http.listen(0, '127.0.0.1', resolve));
const port = server.http.address().port;
const client = io('http://127.0.0.1:' + port, { transports: ['websocket'] });
console.log(port);

const wait = async (check) => {
  const until = Date.now() + 12000;
  while (!check()) {
    if (Date.now() > until) throw Error('Timed out waiting for host');
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
};
let offer;
client.on('signal', (message) => {
  if (message.msgType === 'nativeWebRtcOffer' && message.data.sdp.includes('m=application')) offer = message;
});
try {
  for await (const command of createInterface({ input: process.stdin })) {
    if (command === 'end') {
      client.emit('end-session');
      await wait(() => !host.data.session);
    } else if (command === 'drop' || command === 'kick') {
      const old = host;
      if (command === 'kick') old.disconnect();
      else old.conn.close();
      await wait(() => host !== old && host.data.deviceId);
    } else if (command === 'offline') {
      await wait(() => !host?.connected);
    } else if (command === 'online') {
      await wait(() => host?.connected && host.data.deviceId && client.connected);
    } else {
      const start = performance.now();
      const result = await client.timeout(3000).emitWithAck('connect-host', {
        ...identity,
        quality: DEFAULT_QUALITY,
        ...(command === 'reject' ? { password: 'wrong' } : {}),
      });
      if (command === 'reject') {
        if (!result.error) throw Error('Accepted invalid credentials');
      } else {
        if (!result.ok) throw Error(result.error);
        const { sessionId } = result;
        if (command === 'cancel') {
          client.emit('end-session');
          await wait(() => !host.data.session);
        } else {
          await wait(() => offer?.sessionId === sessionId);
          client.emit('signal', {
            sessionId,
            msgType: 'nativeWebRtcAnswer',
            data: { negotiationId: 1, offer: offer.data.sdp },
          });
          await wait(() => ready === sessionId);
          console.log('connected ' + Math.round(performance.now() - start));
          continue;
        }
      }
    }
    console.log('ok');
  }
} finally {
  client.disconnect();
  await server.close();
}
