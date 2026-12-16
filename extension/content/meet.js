'use strict';
// Panda for Google Meet: the content script's main loop. While you're in a call it reports to the
// extension's background (which forwards to the Panda app on this Mac):
//   meeting  — joined / left, with the meeting code and title
//   roster   — you and everyone else, by Meet's participant id
//   speaking — when Meet shows someone else talking, and when they stop
//   caption  — Meet's captions with the speaker's name, if you have captions on
// Message formats: extension/README.md.

(() => {
  const tracker = new PandaCore.SpeakingTracker();
  const captions = new PandaCore.CaptionCommitter();
  const stats = { speakingEvents: 0, captionLines: 0, lastSpeaker: null, lastSpeakerAt: null };
  let people = new Map();
  let me = '';
  let joined = false;
  let port = null;
  let lastRoster = '';
  let lastRosterAt = 0;
  const timers = [];

  const watcher = new PandaDom.SpeakingWatcher((id, now) => {
    const person = people.get(id);
    if (person && !person.self) tracker.activity(id, person.name, now);
  });

  // MARK: - Talking to the background

  /** False once the extension was reloaded or removed: this copy of the script is orphaned. */
  function alive() {
    try { return Boolean(chrome.runtime && chrome.runtime.id); } catch { return false; }
  }

  function connect() {
    if (port || !alive()) return;
    try {
      port = chrome.runtime.connect({ name: 'meet' });
    } catch {
      port = null;
      return;
    }
    port.onDisconnect.addListener(() => {
      port = null;
      // The background restarted (it sleeps when idle): say where we are again.
      if (alive()) setTimeout(() => { if (joined) announce(); }, 1000);
    });
  }

  function send(message) {
    if (!alive()) return stop();
    connect();
    try {
      port?.postMessage(message);
    } catch {
      port = null;
    }
  }

  // MARK: - The call

  function announce() {
    send({ type: 'meeting', state: 'joined', code: PandaCore.meetingCode(location.pathname),
      title: PandaDom.meetingTitle(), at: Date.now() });
    lastRoster = '';
    sendRoster();
  }

  function checkCall() {
    const inCall = PandaDom.inCall();
    if (inCall && !joined) {
      joined = true;
      me = PandaDom.selfName();
      refreshPeople();
      announce();
    } else if (!inCall && joined) {
      leave();
    }
  }

  function leave() {
    if (!joined) return;
    const now = Date.now();
    for (const event of tracker.stopAll(now)) send({ type: 'speaking', ...event });
    for (const line of captions.flush()) send({ type: 'caption', at: now, ...line });
    send({ type: 'meeting', state: 'left', at: now });
    joined = false;
  }

  function refreshPeople() {
    if (!me) me = PandaDom.selfName();
    people = PandaDom.participants(me);
    watcher.scan(people);
  }

  function sendRoster() {
    refreshPeople();
    const self = [...people.entries()].find(([, p]) => p.self);
    const roster = {
      self: self ? { id: self[0], name: me || self[1].name } : (me ? { id: '', name: me } : null),
      people: [...people.entries()].filter(([, p]) => p.name).map(([id, p]) => ({ id, name: p.name })),
    };
    const key = JSON.stringify(roster);
    const now = Date.now();
    if (key === lastRoster && now - lastRosterAt < 30_000) return;
    lastRoster = key;
    lastRosterAt = now;
    send({ type: 'roster', at: now, ...roster });
  }

  function tickSpeaking() {
    for (const event of tracker.tick(Date.now())) {
      send({ type: 'speaking', ...event });
      if (event.on) {
        stats.speakingEvents += 1;
        stats.lastSpeaker = event.name;
        stats.lastSpeakerAt = event.at;
      }
    }
  }

  function readCaptions() {
    const region = PandaDom.captionRegion();
    const blocks = region
      ? PandaDom.captionBlocks(region.el).filter((b) => !PandaCore.isSelfLabel(b.name) && PandaCore.cleanName(b.name) !== me)
      : [];
    const now = Date.now();
    for (const line of captions.update(blocks, now)) {
      send({ type: 'caption', at: now, ...line });
      stats.captionLines += 1;
    }
  }

  function every(ms, task, onlyInCall = true) {
    timers.push(setInterval(() => {
      if (onlyInCall && !joined) return;
      try { task(); } catch (error) { console.debug('[Panda]', error); }
    }, ms));
  }

  function stop() {
    for (const timer of timers) clearInterval(timer);
    timers.length = 0;
  }

  every(1000, checkCall, false);
  every(2000, sendRoster);
  every(150, tickSpeaking);
  every(400, readCaptions);
  window.addEventListener('pagehide', leave);

  // The popup asks what this page offers ("Copy report"): names and counts, no caption text.
  chrome.runtime.onMessage.addListener((message, _sender, reply) => {
    if (message?.type !== 'report') return false;
    reply({ ...PandaDom.report(me, people), joined, stats: { ...stats }, speakingNow: tracker.speakingNow });
    return false;
  });
})();
