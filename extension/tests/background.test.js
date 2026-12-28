'use strict';
// node --test extension/tests/*.test.js
const test = require('node:test');
const assert = require('node:assert/strict');

test('a call whose tab was closed is reported as left; a reloaded one goes on', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout', 'setInterval', 'Date'], now: 1_000_000 });
  let onConnect;
  const sent = [];
  globalThis.chrome = { runtime: { id: 'x', getManifest: () => ({ version: '0' }), onConnect: { addListener: (f) => { onConnect = f; } }, onMessage: { addListener() {} } } };
  globalThis.WebSocket = class {
    static OPEN = 1;
    readyState = 1;
    constructor() { globalThis.socket = this; }
    send(text) { sent.push(JSON.parse(text)); }
  };
  await import('../background.js');
  const page = () => {
    const port = { name: 'meet', onMessage: { addListener: (f) => { port.say = f; } }, onDisconnect: { addListener: (f) => { port.close = f; } } };
    onConnect(port);
    return port;
  };
  const states = () => sent.filter((m) => m.type === 'meeting').map((m) => m.state);
  const joined = { type: 'meeting', state: 'joined', app: 'zoom', code: '1', at: 1 };

  const first = page();
  globalThis.socket.onmessage({ data: '{"type":"welcome","recording":false}' });
  first.say(joined);
  first.close();
  t.mock.timers.tick(3000);
  const second = page();
  second.say(joined);
  t.mock.timers.tick(10_000);
  assert.deepEqual(states(), ['joined', 'joined'], 'reloaded');

  second.close();
  t.mock.timers.tick(5000);
  assert.deepEqual(states(), ['joined', 'joined', 'left']);
  assert.equal(sent.at(-1).at, 1_013_000, 'when the tab went');

  const third = page();
  third.say(joined);
  third.say({ ...joined, state: 'left' });
  third.close();
  t.mock.timers.tick(10_000);
  assert.deepEqual(states().slice(3), ['joined', 'left'], 'said once');

  // Two tabs in calls: the first is reported, then the other.
  sent.length = 0;
  const mine = page();
  const guest = page();
  const roster = (name) => ({ type: 'roster', app: 'teams', self: { id: '', name }, people: [], at: 1 });
  mine.say({ ...joined, code: 'mine' });
  guest.say({ ...joined, code: 'guest' });
  mine.say(roster('Sneha'));
  guest.say(roster('riya'));
  guest.say({ type: 'speaking', id: 'x', name: 'Sneha', on: true, at: 2 });
  assert.deepEqual(sent.map((m) => m.code || m.self?.name), ['mine', 'Sneha']);
  mine.close();
  guest.say(roster('riya'));
  assert.equal(sent.length, 2, 'not before the first call is over');
  t.mock.timers.tick(5000);
  assert.deepEqual(sent.slice(2).map((m) => m.state === 'left' ? 'left' : m.code || m.self?.name), ['left', 'guest', 'riya']);
  guest.say({ ...joined, state: 'left' });
  assert.equal(sent.at(-1).state, 'left');
});
