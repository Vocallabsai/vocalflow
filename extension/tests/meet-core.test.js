'use strict';
// node --test extension/tests
const test = require('node:test');
const assert = require('node:assert/strict');
const { cleanName, isSelfLabel, meetingCode, meetingTitle, SpeakingTracker, CallPresence } =
  require('../content/meet-core.js');

test('names lose the "(You)" mark and stray commas', () => {
  assert.equal(cleanName('  Riya   Sharma (You), '), 'Riya Sharma');
  assert.equal(cleanName('Aman (आप)'), 'Aman');
  assert.equal(cleanName(''), '');
  assert.equal(cleanName(undefined), '');
  assert.equal(cleanName('x'.repeat(81)), '');
  // A lowercase or one-word display name is still a name.
  assert.equal(cleanName('test'), 'test');
});

test('a name Meet wrote twice is kept once', () => {
  assert.equal(cleanName('SNEHA MISHRASNEHA MISHRA'), 'SNEHA MISHRA');
  assert.equal(cleanName('Riya Sharma Riya Sharma'), 'Riya Sharma');
  assert.equal(cleanName('KRISH KUMARKRISH KUMAR (You)'), 'KRISH KUMAR');
  assert.equal(cleanName('Ali Ali'), 'Ali Ali', 'a one-word name repeated with a space is a real name');
  assert.equal(cleanName('Anna'), 'Anna');
});

test('Meet calls the user "You"', () => {
  assert.ok(isSelfLabel('You'));
  assert.ok(isSelfLabel(' du '));
  assert.ok(!isSelfLabel('Riya'));
});

test('meeting code and title come from the URL and the tab title', () => {
  assert.equal(meetingCode('/abc-defg-hij'), 'abc-defg-hij');
  assert.equal(meetingCode('/abc-defg-hij?authuser=1'), 'abc-defg-hij');
  assert.equal(meetingCode('/abc-defg-hij/'), 'abc-defg-hij');
  assert.equal(meetingCode('/landing'), null);
  assert.equal(meetingTitle('Meet - Weekly sync', 'abc-defg-hij'), 'Weekly sync');
  assert.equal(meetingTitle('Meet – abc-defg-hij', 'abc-defg-hij'), null);
  assert.equal(meetingTitle('Google Meet', 'abc-defg-hij'), null);
});

test('a burst of tile activity is speaking; silence ends it', () => {
  const tracker = new SpeakingTracker();
  tracker.activity('p2', 'Riya', 1000);
  assert.deepEqual(tracker.tick(1050), [], 'one flicker is not speech');
  tracker.activity('p2', 'Riya', 1200);
  assert.deepEqual(tracker.tick(1250), [{ id: 'p2', name: 'Riya', on: true, at: 1000 }]);
  tracker.activity('p2', 'Riya', 1600);
  assert.deepEqual(tracker.tick(2000), [], 'still talking');
  assert.deepEqual(tracker.speakingNow, ['Riya']);
  assert.deepEqual(tracker.tick(2500), [{ id: 'p2', name: 'Riya', on: false, at: 1700 }]);
  assert.deepEqual(tracker.speakingNow, []);
});

test('hits too far apart never count as speaking', () => {
  const tracker = new SpeakingTracker();
  for (const t of [0, 1000, 2000, 3000]) {
    tracker.activity('p3', 'Aman', t);
    assert.deepEqual(tracker.tick(t + 10), []);
  }
});

test('leaving the call ends everyone who was speaking', () => {
  const tracker = new SpeakingTracker();
  tracker.activity('p2', 'Riya', 0);
  tracker.activity('p2', 'Riya', 100);
  tracker.tick(150);
  assert.deepEqual(tracker.stopAll(400), [{ id: 'p2', name: 'Riya', on: false, at: 200 }]);
});

test('tiles dropping out for a few seconds is not leaving the call', () => {
  const call = new CallPresence({ grace: 15000 });
  assert.equal(call.update({ onCallPage: true, tilesShown: false }, 0), null, 'the lobby, before joining');
  assert.equal(call.update({ onCallPage: true, tilesShown: true }, 1000), 'joined');
  // Screen sharing: the tiles go for 12 s, come back, go again.
  assert.equal(call.update({ onCallPage: true, tilesShown: false }, 2000), null);
  assert.ok(call.unsure);
  assert.equal(call.update({ onCallPage: true, tilesShown: false }, 14000), null);
  assert.equal(call.update({ onCallPage: true, tilesShown: true }, 15000), null);
  assert.ok(!call.unsure);
  assert.equal(call.update({ onCallPage: true, tilesShown: false }, 20000), null);
  // Gone for 15 s: the call is over.
  assert.equal(call.update({ onCallPage: true, tilesShown: false }, 35000), 'left');
  assert.equal(call.update({ onCallPage: true, tilesShown: false }, 36000), null, 'only once');
});

test('leaving the meeting page ends the call at once', () => {
  const call = new CallPresence();
  call.update({ onCallPage: true, tilesShown: true }, 0);
  assert.equal(call.update({ onCallPage: false, tilesShown: false }, 500), 'left');
  assert.equal(call.leave(), null, 'nothing more to leave');
});

test('a hidden Meet tab has no tiles, and that is not leaving the call', () => {
  const call = new CallPresence({ grace: 15000 });
  call.update({ onCallPage: true, tilesShown: true }, 0);
  // The user switches to Panda's window for minutes: Chrome stops drawing Meet's tiles.
  assert.equal(call.update({ onCallPage: true, tilesShown: false, hidden: true }, 1000), null);
  assert.equal(call.update({ onCallPage: true, tilesShown: false, hidden: true }, 300000), null);
  assert.ok(call.unsure, 'keep the last list of people meanwhile');
  assert.ok(call.inCall);
  assert.equal(call.update({ onCallPage: true, tilesShown: true }, 301000), null, 'back in view: same call');
  assert.ok(!call.unsure);
  // In view with no tiles for 15 s (the "you left the meeting" screen): over.
  call.update({ onCallPage: true, tilesShown: false, hidden: false }, 302000);
  assert.equal(call.update({ onCallPage: true, tilesShown: false, hidden: false }, 317000), 'left');
});
