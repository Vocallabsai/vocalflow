// AgentPanda's Chrome extension: the background service worker. It keeps one WebSocket to the Panda app on
// this Mac and forwards what the Meet tab reports. The socket lives here, not in the Meet page:
// Chrome asks before a website talks to localhost, but an extension's own pages and workers may.
//
// Chrome stops an idle service worker after 30 s. While Panda is connected a ping every 20 s keeps
// it running (Chrome 116+); if it does stop, the Meet tab's next message starts it again and it
// reconnects. Messages wait in a short queue while Panda isn't running.

/** Must match `MeetExtensionBridge.defaultPort` in the Panda app. */
export const PANDA_PORT = 47823;
const PANDA_URL = `ws://127.0.0.1:${PANDA_PORT}`;
const VERSION = chrome.runtime.getManifest().version;
const MAX_QUEUE = 500;
const RETRY_MS = [1000, 2000, 5000, 10000, 20000];

let socket = null;
let link = 'offline'; // 'connecting' | 'connected' | 'offline'
let recording = false;
let retries = 0;
let retryTimer = null;
let pingTimer = null;
let queue = [];
const meetPorts = new Set();
// Every page in a call, with its latest meeting and roster, and the one whose call is reported: the
// first. Another tab in a call (a second meeting, or a guest in the same one) waits for it to end.
const calls = new Map();
let callPort = null;
const GONE_MS = 5000;
// The latest meeting and roster, re-sent whenever the socket (re)opens.
let meeting = null;
let roster = null;
const stats = { speakingEvents: 0, lastSpeaker: null, lastSpeakerAt: null };

function connect() {
  if (socket || retryTimer) return;
  link = 'connecting';
  let ws;
  try {
    ws = new WebSocket(PANDA_URL);
  } catch {
    return scheduleRetry();
  }
  socket = ws;
  ws.onopen = () => {
    ws.send(JSON.stringify({ type: 'hello', v: 1, version: VERSION }));
    pingTimer = setInterval(() => ws.readyState === WebSocket.OPEN && ws.send('{"type":"ping"}'), 20_000);
  };
  ws.onmessage = (event) => {
    let message;
    try { message = JSON.parse(event.data); } catch { return; }
    if (message.type === 'welcome') {
      link = 'connected';
      retries = 0;
      recording = Boolean(message.recording);
      if (meeting) ws.send(JSON.stringify(meeting));
      if (roster) ws.send(JSON.stringify(roster));
      for (const queued of queue) ws.send(JSON.stringify(queued));
      queue = [];
    } else if (message.type === 'status') {
      recording = Boolean(message.recording);
    }
  };
  ws.onclose = () => {
    clearInterval(pingTimer);
    pingTimer = null;
    if (socket === ws) socket = null;
    link = 'offline';
    recording = false;
    // Keep trying only while a Meet tab needs Panda.
    if (meetPorts.size > 0) scheduleRetry();
  };
  ws.onerror = () => {}; // onclose follows
}

function scheduleRetry() {
  if (retryTimer) return;
  link = 'offline';
  const wait = RETRY_MS[Math.min(retries, RETRY_MS.length - 1)];
  retries += 1;
  retryTimer = setTimeout(() => {
    retryTimer = null;
    connect();
  }, wait);
}

function forward(message) {
  if (socket && link === 'connected' && socket.readyState === WebSocket.OPEN) {
    socket.send(JSON.stringify(message));
    return;
  }
  // The meeting and roster go first on reconnect anyway; queue the rest.
  if (message.type === 'speaking') {
    queue.push(message);
    if (queue.length > MAX_QUEUE) queue.splice(0, queue.length - MAX_QUEUE);
  }
  connect();
}

function fromMeet(message, port) {
  if (!message || typeof message.type !== 'string') return;
  const joined = message.type === 'meeting' && message.state === 'joined';
  if (joined) {
    calls.set(port, { meeting: message, roster: null });
    callPort ??= port;
  } else if (message.type === 'roster' && calls.has(port)) {
    calls.get(port).roster = message;
  }
  const waiting = port !== callPort && (callPort !== null || calls.has(port));
  const left = message.type === 'meeting' && !joined;
  if (left) calls.delete(port);
  if (waiting) return;
  switch (message.type) {
    case 'meeting':
      meeting = message;
      if (left) roster = null;
      break;
    case 'roster':
      roster = message;
      break;
    case 'speaking':
      if (message.on) {
        stats.speakingEvents += 1;
        stats.lastSpeaker = message.name || null;
        stats.lastSpeakerAt = message.at;
      }
      break;
    default:
      return;
  }
  forward(message);
  if (left) nextCall();
}

/** The reported call is over: goes on with another tab's, if one is in a call. */
function nextCall() {
  callPort = calls.keys().next().value ?? null;
  if (!callPort) return;
  ({ meeting, roster } = calls.get(callPort));
  forward(meeting);
  if (roster) forward(roster);
}

chrome.runtime.onConnect.addListener((port) => {
  if (port.name !== 'meet') return;
  meetPorts.add(port);
  connect();
  port.onMessage.addListener((message) => fromMeet(message, port));
  port.onDisconnect.addListener(() => {
    meetPorts.delete(port);
    calls.delete(port);
    if (port !== callPort) return;
    callPort = null;
    // A closed tab may have had no time to say "left"; a reloaded one is back within seconds and
    // says so again.
    const at = Date.now();
    setTimeout(() => {
      if (!callPort && meeting?.state === 'joined') fromMeet({ type: 'meeting', state: 'left', at }, null);
    }, GONE_MS);
  });
});

// The popup's questions, and its Start / Stop notes button.
chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message?.type === 'command') {
    // Only the toolbar popup (no tab) may ask, and only for these two.
    const fromPopup = sender.id === chrome.runtime.id && !sender.tab;
    if (!fromPopup || !['start', 'stop'].includes(message.action)) {
      reply({ ok: false });
      return false;
    }
    const linked = socket && link === 'connected' && socket.readyState === WebSocket.OPEN;
    if (linked) socket.send(JSON.stringify({ type: 'command', action: message.action }));
    reply({ ok: Boolean(linked) });
    return false;
  }
  if (message?.type === 'status') {
    if (!socket) connect();
    reply({
      version: VERSION,
      link,
      recording,
      meeting: meeting && meeting.state === 'joined'
        ? { app: meeting.app || 'meet', code: meeting.code || null, title: meeting.title || null,
            self: roster?.self?.name || null,
            people: (roster?.people || []).map((p) => p.name).filter((n) => n && n !== roster?.self?.name) }
        : null,
      stats: { ...stats },
      queued: queue.length,
    });
  }
  return false;
});
