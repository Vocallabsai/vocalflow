'use strict';
// AgentPanda's Chrome extension: everything that reads Teams' web page. Same shape as zoom-dom.js. It uses Teams'
// own test ids and spoken labels, not its generated class names, and reads names and the speaking
// outline only, never chat or captions. When Teams changes, this is the file to fix.

const PandaDom = (() => {
  // Drawn around each other person's tile; lit while their microphone carries sound.
  const OUTLINE = '[data-tid="voice-level-stream-outline"]';
  const LIT_CLASS = 'vdi-frame-occlusion';
  const NAME_TAG = '[data-tid="participant-info-nametag"]';
  const OWN_TILE = '[aria-label^="Myself video, "]';

  const idOf = (name) => `teams:${name.toLowerCase()}`;

  function nameOf(outline) {
    const tag = outline.parentElement?.querySelector(NAME_TAG) || outline.closest('[role="menuitem"]')?.querySelector(NAME_TAG);
    const label = outline.closest('[aria-label]')?.getAttribute('aria-label') || '';
    const wrapper = outline.closest('[data-stream-type][data-tid]')?.getAttribute('data-tid') || '';
    return PandaCore.cleanName(tag?.textContent || '') || PandaCore.teamsName(label) || PandaCore.cleanName(wrapper);
  }

  // Teams' newer tiles say it outright (seen in its code, 2026-12-28); older ones only draw it.
  const saysSo = (outline) => outline.hasAttribute('data-is-speaking');

  function isLit(outline) {
    if (saysSo(outline)) return outline.getAttribute('data-is-speaking') === 'true';
    if (outline.classList.contains(LIT_CLASS)) return true;
    // Teams draws the outline as ::before and fades it with opacity. No ::before also reads as 1.
    const style = getComputedStyle(outline, '::before');
    return Boolean(style.content) && style.content !== 'none' && style.content !== 'normal' && parseFloat(style.opacity) > 0.5;
  }

  function selfName() {
    return PandaCore.teamsOwnName(document.querySelector(OWN_TILE)?.getAttribute('aria-label') || '');
  }

  function participants(me) {
    const people = new Map();
    if (me) people.set(idOf(me), { name: me, self: true, elements: [] });
    for (const outline of document.querySelectorAll(OUTLINE)) {
      const name = nameOf(outline);
      if (name && !people.has(idOf(name))) people.set(idOf(name), { name, self: false, elements: [] });
    }
    return people;
  }

  /** Teams shows no count to check against, so names come from who talks, not from "only one other". */
  function listsEveryone() { return false; }

  function speakingNow() {
    const outlines = [...document.querySelectorAll(OUTLINE)];
    const lit = [...new Set(outlines.filter(isLit).map(nameOf).filter(Boolean))];
    // Everyone lit at once is Teams drawing it another way, not three people talking.
    return lit.length >= 3 && lit.length === outlines.length && !outlines.every(saysSo) ? [] : lit.map(idOf);
  }

  /** Teams' address doesn't say which meeting it is. */
  function code() { return null; }

  function inCall() {
    return Boolean(document.querySelector(`${OUTLINE}, ${OWN_TILE}`));
  }

  function meetingTitle() {
    return PandaCore.teamsTitle(document.title);
  }

  /** What the page offers, for the popup's "Copy report" (names and counts). */
  function report(me, people) {
    const outlines = [...document.querySelectorAll(OUTLINE)];
    return {
      app: 'teams', url: location.host, inCall: inCall(), selfName: me || null,
      participants: [...people.values()].map((p) => ({ name: p.name, self: p.self })),
      hooks: { outlines: outlines.length, lit: outlines.filter(isLit).length, unnamed: outlines.filter((o) => !nameOf(o)).length,
        nameTags: document.querySelectorAll(NAME_TAG).length, ownTiles: document.querySelectorAll(OWN_TILE).length },
    };
  }

  return { app: 'teams', code, selfName, participants, listsEveryone, speakingNow, inCall, meetingTitle, report };
})();

if (typeof module !== 'undefined') module.exports = PandaDom;
