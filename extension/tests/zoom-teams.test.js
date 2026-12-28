'use strict';
// node --test extension/tests/*.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const core = require('../content/meet-core.js');

test('Zoom: meeting number from the web client address', () => {
  assert.equal(core.zoomCode('/wc/93112345678/join'), '93112345678');
  assert.equal(core.zoomCode('/wc/join/93112345678'), '93112345678');
  assert.equal(core.zoomCode('/wc/home'), null);
});

test('Zoom: a row gives the name and whether it is the user', () => {
  assert.deepEqual(core.zoomRow('Sneha Mishra (Host, me),computer audio muted,video off'), { name: 'Sneha Mishra', self: true });
  assert.deepEqual(core.zoomRow('Sharma, Riya,computer audio unmuted,video on'), { name: 'Sharma, Riya', self: false });
  assert.deepEqual(core.zoomRow('Anna (EU)'), { name: 'Anna (EU)', self: false });
  assert.deepEqual(core.zoomRow(''), { name: '', self: false });
});

test('Zoom: how many are in the call', () => {
  assert.equal(core.zoomCount('open the participants list pane,[2] particpants'), 2);
  assert.equal(core.zoomCount('open the manage participants list pane,13 particpants'), 13);
  assert.equal(core.zoomCount('open the participants list pane, 1 participants'), 1);
  assert.equal(core.zoomCount('Participants (12)'), 12);
  assert.equal(core.zoomCount('close the participants list pane'), null);
  assert.equal(core.zoomCount(''), null);
});

test('Teams: names from tile labels', () => {
  assert.equal(core.teamsName('Sharma, Riya (Guest), muted, video is on, Context menu is available'), 'Sharma, Riya');
  assert.equal(core.teamsName('More options'), '');
  assert.equal(core.teamsOwnName('Myself video, Sneha Mishra, Unmuted, Has context menu'), 'Sneha Mishra');
  assert.equal(core.teamsTitle('(2) Weekly sync | Microsoft Teams'), 'Weekly sync');
  assert.equal(core.teamsTitle('Calendar | Microsoft Teams'), null);
  assert.equal(core.teamsTitle('Community | Meeting with Sneha Mishra | Microsoft Teams', true), 'Meeting with Sneha Mishra');
  assert.equal(core.teamsTitle('Chat | Weekly sync | Contoso | sneha@contoso.com | Microsoft Teams', true), 'Weekly sync');
  assert.equal(core.teamsTitle('Community | Microsoft Teams', true), null);
  assert.equal(core.teamsTitle('Microsoft Teams meeting | Microsoft Teams'), null);
});

test('asked once a second in a hidden tab, talking is one stretch', () => {
  const tracker = new core.SpeakingTracker({ window: 2200, quiet: 1300 });
  const events = [];
  for (let t = 0; t <= 8000; t += 150) {
    if (t <= 5000 && t % 1050 === 0) tracker.activity('zoom:riya', 'Riya', t);
    events.push(...tracker.tick(t));
  }
  assert.deepEqual(events.map((e) => e.on), [true, false]);
  assert.equal(events[0].at, 0);
});

test('Meet: how many joined, from the People button', () => {
  assert.equal(core.meetCount('People - 3 joined'), 3);
  assert.equal(core.meetCount('People'), null);
  assert.equal(core.meetCount('3 joined'), null);
});

test('Zoom: two people of one name are two people', () => {
  assert.deepEqual(core.numbered(['Sneha', 'riya', 'Riya', 'Aman']), ['Sneha', 'Riya', 'riya (2)', 'Aman']);
  assert.deepEqual(core.numbered(['Riya', 'riya']), core.numbered(['riya', 'Riya']));
  assert.deepEqual(core.numbered([]), []);
});

test('Zoom in other languages: the user\'s own row, host and guests', () => {
  for (const tag of ['(Mich)', '(Moderator, Ich)', '(Anfitrión, yo)', '(ホスト、自分)', '（主持人，我）', '(организатор, я)', '(나)']) {
    assert.deepEqual(core.zoomRow(`Riya Sharma ${tag}`), { name: 'Riya Sharma', self: true }, tag);
  }
  assert.deepEqual(core.zoomRow('Riya Sharma (Mich),computer audio unmuted,video on'), { name: 'Riya Sharma', self: true });
  assert.deepEqual(core.zoomRow('Jan (Gast)'), { name: 'Jan', self: false });
  assert.deepEqual(core.zoomRow('Riya (she/her)'), { name: 'Riya (she/her)', self: false });
  assert.equal(core.zoomCount('12'), 12);
});

test('Teams in other languages: names without what follows them', () => {
  assert.equal(core.teamsName('Sharma, Riya, stummgeschaltet, Video ist ein, weist Kontextmenü auf'), 'Sharma, Riya');
  assert.equal(core.teamsName('रिया, म्यूट किया गया, वीडियो जारी है, इसमें प्रसंग मेनू है'), 'रिया');
  assert.equal(core.teamsName('ريا، تم كتم صوته، الفيديو قيد التشغيل, لها قائمة سياق'), 'ريا');
  assert.equal(core.teamsOwnName('自分のビデオ, Sneha Mishra, コンテキスト メニューあり'), 'Sneha Mishra');
  assert.equal(core.teamsOwnName('Vidéo de moi-même, Mishra, Sneha, Dispose d’un menu contextuel'), 'Mishra, Sneha');
  assert.equal(core.teamsPerson('Riya (Gast)'), 'Riya');
  assert.equal(core.teamsPerson('Anna (EU)'), 'Anna (EU)');
  assert.equal(core.teamsTitle('Kalender | Microsoft Teams'), null);
});
