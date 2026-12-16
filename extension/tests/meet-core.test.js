'use strict';
// node --test extension/tests
const test = require('node:test');
const assert = require('node:assert/strict');
const { cleanName, isSelfLabel, meetingCode, meetingTitle, SpeakingTracker, CaptionCommitter } =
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

test('captions call the user "You"', () => {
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

test('a growing caption is sent once it settles, then only its new words', () => {
  const captions = new CaptionCommitter({ settle: 1000 });
  assert.deepEqual(captions.update([{ key: 'b1', name: 'Riya', text: 'Friday' }], 0), []);
  assert.deepEqual(captions.update([{ key: 'b1', name: 'Riya', text: 'Friday works' }], 400), []);
  assert.deepEqual(captions.update([{ key: 'b1', name: 'Riya', text: 'Friday works' }], 1500),
    [{ name: 'Riya', text: 'Friday works', start: 0, end: 400 }]);
  assert.deepEqual(captions.update([{ key: 'b1', name: 'Riya', text: 'Friday works' }], 3000), [], 'nothing new');
  captions.update([{ key: 'b1', name: 'Riya', text: 'Friday works. Priya will finish it.' }], 3200);
  assert.deepEqual(captions.update([{ key: 'b1', name: 'Riya', text: 'Friday works. Priya will finish it.' }], 4300),
    [{ name: 'Riya', text: '. Priya will finish it.', start: 3200, end: 3200 }]);
});

test('a caption block that disappears is sent at once', () => {
  const captions = new CaptionCommitter({ settle: 1000 });
  captions.update([{ key: 'b1', name: 'Aman', text: 'Can we move it' }], 0);
  assert.deepEqual(captions.update([], 200), [{ name: 'Aman', text: 'Can we move it', start: 0, end: 0 }]);
  captions.update([{ key: 'b2', name: 'Riya', text: 'Sure' }], 300);
  assert.deepEqual(captions.flush(), [{ name: 'Riya', text: 'Sure', start: 300, end: 300 }]);
});
