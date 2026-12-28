'use strict';
// Panda (the Chrome extension for Google Meet): everything that reads Meet's page. Meet's class names are obfuscated and
// change with its releases, so each reader tries the most stable hooks first (data-* attributes,
// jsname, ARIA) and falls back to structure. When Meet changes, this is the file to fix; the
// popup's "Copy report" shows which hooks still match.

const PandaDom = (() => {
  // Each participant's tile (and their row in the People panel) carries this attribute.
  const PARTICIPANT = '[data-participant-id]';
  const NAME_IN_TILE = '[data-self-name], [jsname="gNMbOd"], .zWfAib, .XEazBc';

  /** The user's own name: the Google Account button says "Google Account: Name (email)". */
  function selfName() {
    for (const el of document.querySelectorAll('[aria-label*=":"]')) {
      const label = el.getAttribute('aria-label') || '';
      const match = /^Google(?:[\s-](?:Account|Konto|conta|compte|cuenta|account|アカウント|账号|帐号))\s*:\s*(.+?)\s*(?:\(|$)/i.exec(label);
      if (match) return PandaCore.cleanName(match[1]);
    }
    const tagged = document.querySelector('[data-self-name]');
    const name = PandaCore.cleanName(tagged?.getAttribute('data-self-name') || '');
    return name && !PandaCore.isSelfLabel(name) ? name : '';
  }

  /** The name shown on a tile (or People-panel row). */
  function nameOf(el) {
    const label = el.querySelector(NAME_IN_TILE);
    const candidates = [
      label?.getAttribute('data-self-name'),
      label?.textContent,
      el.getAttribute('aria-label'),
    ];
    for (const raw of candidates) {
      const name = PandaCore.cleanName(raw || '');
      if (name && !PandaCore.isSelfLabel(name)) return name;
    }
    return '';
  }

  /** Whether a tile is the user's own ("(You)" next to the name, or Meet's self marker). */
  function isSelfTile(el, me) {
    const label = el.querySelector(NAME_IN_TILE);
    const text = `${label?.textContent || ''} ${el.getAttribute('aria-label') || ''}`;
    if (/\(\s*(you|vous|du|sie|tú|tu|ty|voi|jij|आप)\s*\)/i.test(text)) return true;
    return Boolean(me) && nameOf(el).toLowerCase() === me.toLowerCase();
  }

  /** Participants by id: { id → { name, self, elements } }. */
  function participants(me) {
    const people = new Map();
    for (const el of document.querySelectorAll(PARTICIPANT)) {
      const id = el.getAttribute('data-participant-id');
      if (!id) continue;
      const person = people.get(id) || { name: '', self: false, marked: false, elements: [] };
      person.elements.push(el);
      if (!person.name) person.name = nameOf(el);
      if (isSelfTile(el, me)) person.self = true;
      if (el.matches('[data-self-name]') || el.querySelector('[data-self-name]')) person.marked = true;
      people.set(id, person);
    }
    // Meet puts data-self-name on the user's own tile. In a real call (2026-12-16) neither the
    // account button nor "(You)" was there, so the user counted as someone else. Trust the
    // marker only when exactly one person has it.
    const marked = [...people.values()].filter((p) => p.marked);
    if (marked.length === 1 && ![...people.values()].some((p) => p.self)) marked[0].self = true;
    return people;
  }

  /**
   * Watches participant tiles for the flicker Meet shows while someone talks (audio bars and
   * outline changing class or style many times a second) and calls `onActivity(id, name)`.
   * Ignores video, buttons and text (hover controls, names) and the moments after the pointer
   * moves over a tile.
   */
  class SpeakingWatcher {
    constructor(onActivity) {
      this.onActivity = onActivity;
      this.watched = new WeakSet();
      this.hoveredAt = new Map(); // id → last pointer movement over its tile
      this.batch = new Set(); // ids with activity at this moment
      this.flushScheduled = false;
    }

    /** Starts watching tiles that appeared since the last call. */
    scan(people) {
      for (const [id, person] of people) {
        for (const el of person.elements) {
          if (this.watched.has(el)) continue;
          this.watched.add(el);
          new MutationObserver((mutations) => this.mutated(id, el, mutations)).observe(el, {
            attributes: true, attributeFilter: ['class', 'style'], subtree: true,
          });
          el.addEventListener('pointermove', () => this.hoveredAt.set(id, Date.now()), { passive: true });
        }
      }
    }

    mutated(id, tile, mutations) {
      if (Date.now() - (this.hoveredAt.get(id) || 0) < 800) return;
      const relevant = mutations.some(({ target }) => {
        if (!(target instanceof Element) || target === tile) return false;
        if (target.closest('video, canvas, button, [role="button"], [role="menu"]')) return false;
        if (target.querySelector('video, canvas')) return false;
        return (target.textContent || '').trim().length === 0;
      });
      if (!relevant) return;
      this.batch.add(id);
      if (!this.flushScheduled) {
        this.flushScheduled = true;
        // Not requestAnimationFrame: it stops while the Meet window is hidden behind another one.
        setTimeout(() => this.flush(), 0);
      }
    }

    /** Many tiles changing at the same moment is a layout change (pinning, resizing), not speech. */
    flush() {
      this.flushScheduled = false;
      const ids = [...this.batch];
      this.batch.clear();
      if (ids.length >= 4) return;
      const now = Date.now();
      for (const id of ids) this.onActivity(id, now);
    }
  }

  /** In a call: a meeting code in the URL and someone's tile on screen. */
  function inCall() {
    return Boolean(PandaCore.meetingCode(location.pathname)) && Boolean(document.querySelector(PARTICIPANT));
  }

  function meetingTitle() {
    const tagged = document.querySelector('[data-meeting-title]')?.getAttribute('data-meeting-title');
    const code = PandaCore.meetingCode(location.pathname);
    return PandaCore.meetingTitle(tagged ? `Meet - ${tagged}` : document.title, code);
  }

  function count() {
    for (const el of document.querySelectorAll('[aria-label^="People" i]')) {
      const number = PandaCore.meetCount(el.getAttribute('aria-label'));
      if (number !== null) return number;
    }
    return null;
  }

  /** Whether Meet's own count says these are all the people. False when it shows no count. */
  function counted(people) {
    return count() === people.size;
  }

  /** What the page offers, for the popup's "Copy report" (names and counts). */
  function report(me, people) {
    return {
      url: location.pathname,
      inCall: inCall(),
      count: count(),
      selfName: me || null,
      participantElements: document.querySelectorAll(PARTICIPANT).length,
      participants: [...people.entries()].map(([id, p]) => ({
        id: id.slice(-6), name: p.name || null, self: p.self, selfMarker: p.marked, elements: p.elements.length,
      })),
      selfMarkers: document.querySelectorAll('[data-self-name]').length,
      nameHooks: Object.fromEntries(NAME_IN_TILE.split(', ').map((s) => [s, document.querySelectorAll(s).length])),
      jsnames: Object.fromEntries(['gNMbOd']
        .map((j) => [j, document.querySelectorAll(`[jsname="${j}"]`).length])),
    };
  }

  function code() {
    return PandaCore.meetingCode(location.pathname);
  }

  return { app: 'meet', code, selfName, participants, counted, SpeakingWatcher, inCall, meetingTitle, report };
})();
