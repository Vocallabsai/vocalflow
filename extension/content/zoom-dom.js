'use strict';
// AgentPanda's Chrome extension: everything that reads Zoom's web client (app.zoom.us/wc/…). Same shape as meet-dom.js,
// with `speakingNow` instead of a watcher: Zoom says who talks with elements and class names, so
// meet.js asks for it four times a second. It reads names and marks only, never chat or captions.
// Zoom usually puts the meeting in a frame (#webclient) of its own page; the script runs in both,
// and only the one with the tiles is in the call. When Zoom changes, this is the file to fix.

const PandaDom = (() => {
  // The same list holds the waiting room and people invited who never came; they aren't in the call.
  const ROW = ['#participants-ul [role="listitem"]', '.participants-li']
    .map((row) => `${row}:not([id^="waitingRoom-li"]):not(.not-joined-item)`).join(', ');
  const ROW_NAME = '.participants-item__display-name';
  const ROW_TAGS = '.participants-item__name-label';
  // Zoom swaps a row's microphone icon for this while that person talks (participants list open).
  const ROW_SPEAKING = '.participants-icon__voip-speaking-icon, .participants-icon__phone-speaking-icon';
  const TILE_NAME = '.video-avatar__avatar-footer';
  const FRAME = '[class*="video-frame"]';
  // The outlined tile in gallery view and in the strip above a speaker or a shared screen.
  // With two people Zoom outlines nobody; the app names a one-to-one call without it.
  const LIT_FRAME = '[class*="__video-frame--active"], [class*="__video-frame--zoomkit-active"]';
  // Speaker view's one big tile, which follows whoever talks (and stays on them in silence).
  const MAIN_FRAME = '.speaker-active-container__video-frame, [class*="single-"][class*="-container__video-frame"]';
  // How many are in the call: the number on the Participants button, in every language; else the
  // button's label ("open the participants list pane, 3 participants") or the open list's heading.
  const COUNT = '.footer-participants-button .footer-button__number-counter';
  const COUNT_LABEL = 'button[aria-label*="participants list pane" i], [aria-label^="Participants ("]';
  // Alone for this long, the one name on screen is the user's (the number can lag on joining).
  const ALONE_FOR = 5000;
  // A big tile that hasn't changed for this long may be pinned, so it stops counting.
  const MAIN_COUNTS_FOR = 45_000;
  let main = { name: '', since: 0 };
  let alone = { name: '', since: 0 };

  const idOf = (name) => `zoom:${name.toLowerCase()}`;

  function tileName(frame) {
    const footer = frame?.querySelector(TILE_NAME);
    return PandaCore.zoomRow(footer?.querySelector('span[title]')?.textContent || footer?.querySelector('span')?.textContent || footer?.textContent || '').name;
  }

  function rows() {
    return [...document.querySelectorAll(ROW)].map((el) => {
      const shown = el.querySelector(ROW_NAME)?.textContent || '';
      const tags = el.querySelector(ROW_TAGS)?.textContent.trim(); // "(Host, me)", apart from the name
      const row = PandaCore.zoomRow(shown && tags ? `${shown} ${tags}` : el.getAttribute('aria-label') || shown);
      return { name: row.name, self: row.self, speaking: Boolean(el.querySelector(ROW_SPEAKING)) };
    }).filter((row) => row.name);
  }

  function selfName() {
    const marked = rows().find((row) => row.self)?.name;
    if (marked) return marked;
    const names = count() === 1 ? [...participants('').values()] : [];
    const name = names.length === 1 ? names[0].name : '';
    if (name !== alone.name) alone = { name, since: Date.now() };
    return name && Date.now() - alone.since >= ALONE_FOR ? name : '';
  }

  function participants(me) {
    const people = new Map();
    // Only the list tells two people of one name apart: a person can have more than one tile.
    const names = [...PandaCore.numbered(rows().map((row) => row.name)),
      ...[...document.querySelectorAll(TILE_NAME)].map((el) => tileName(el.parentElement))];
    // The list adds pronouns to a name, "Riya (she/her)"; her tile may not.
    const known = (name) => [...people.keys()].some((id) => id === idOf(name) || id.startsWith(`${idOf(name)} (`));
    for (const name of names) {
      if (name && !known(name)) people.set(idOf(name), { name, self: Boolean(me) && name.toLowerCase() === me.toLowerCase(), elements: [] });
    }
    return people;
  }

  /** How many Zoom says are in the call, or null. */
  function count() {
    const shown = [...document.querySelectorAll(COUNT)].map((el) => el.textContent);
    const said = [...document.querySelectorAll(COUNT_LABEL)].map((el) => el.getAttribute('aria-label'));
    return [...shown, ...said].map(PandaCore.zoomCount).find((number) => number !== null) ?? null;
  }

  /** Whether everyone in the call is on the list: Zoom draws only the tiles and rows that fit. */
  function listsEveryone(people) {
    return count() === people.size;
  }

  /** Ids of whoever Zoom shows talking: the list's icon, else the outlined tile, else the big one. */
  function speakingNow(now) {
    if (count() === 1) return []; // alone: the big tile is the user
    const talking = rows().filter((row) => row.speaking).map((row) => row.name);
    if (talking.length) return talking.map(idOf);
    const lit = [...document.querySelectorAll(LIT_FRAME)].map(tileName).filter(Boolean);
    if (lit.length) return [...new Set(lit)].map(idOf);
    if (document.querySelector(ROW)) return []; // the list is open and shows nobody talking
    const big = document.querySelectorAll(MAIN_FRAME);
    const name = big.length === 1 ? tileName(big[0]) : ''; // several pinned tiles, none outlined: nobody
    if (name !== main.name) main = { name, since: now };
    return name && now - main.since < MAIN_COUNTS_FOR ? [idOf(name)] : [];
  }

  function code() {
    return PandaCore.zoomCode(location.pathname);
  }

  function inCall() {
    return Boolean(code()) && Boolean(document.querySelector(`${TILE_NAME}, ${ROW}`));
  }

  /** Zoom's tab title is only "Zoom" or the like. */
  function meetingTitle() { return null; }

  /** What the page offers, for the popup's "Copy report" (names and counts). */
  function report(me, people) {
    const found = (selector) => document.querySelectorAll(selector).length;
    return {
      app: 'zoom', url: location.pathname.replace(/\d{5,}/g, '…'), inCall: inCall(), selfName: me || null, count: count(),
      participants: [...people.values()].map((p) => ({ name: p.name, self: p.self })),
      hooks: { rows: found(ROW), rowNames: found(ROW_NAME), rowSpeaking: found(ROW_SPEAKING), tileNames: found(TILE_NAME),
        frames: found(FRAME), litFrames: found(LIT_FRAME), mainFrames: found(MAIN_FRAME), webclient: found('#webclient') },
      frameClasses: [...new Set([...document.querySelectorAll(FRAME)].map((el) => String(el.getAttribute('class'))))].slice(0, 12),
    };
  }

  return { app: 'zoom', code, selfName, participants, listsEveryone, speakingNow, inCall, meetingTitle, report };
})();

if (typeof module !== 'undefined') module.exports = PandaDom;
