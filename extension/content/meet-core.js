'use strict';
// Panda (the Chrome extension for Google Meet): the pure parts of the content script (no DOM, no chrome.*), so they can
// be tested with `node --test extension/tests`. Loaded first; the other content scripts share
// this global scope (content scripts can't be ES modules) and use `PandaCore`.

const PandaCore = (() => {
  // "(You)" as Meet writes it after the user's own name, in the languages it's most used in.
  const YOU_MARK = /\s*\(\s*(you|vous|du|sie|tú|tu|ty|voi|jij|あなた|您|你|나|आप)\s*\)\s*$/i;
  // What Meet shows instead of the user's name ("You"), in the same languages.
  const SELF_LABELS = new Set(['you', 'vous', 'du', 'sie', 'tú', 'tu', 'ty', 'voi', 'jij', 'あなた', '您', '你', '나', 'आप']);

  /** "Riya Sharma (You)," → "Riya Sharma". Empty for nothing usable. */
  function cleanName(raw) {
    if (typeof raw !== 'string') return '';
    let name = raw.replace(/\s+/g, ' ').replace(/[,\s]+$/, '').replace(YOU_MARK, '').replace(/[,\s]+$/, '').trim();
    name = undouble(name);
    return name.length > 0 && name.length <= 80 ? name : '';
  }

  /**
   * Meet's name element holds the name twice (a visible copy and a hidden one), so its text reads
   * "Riya SharmaRiya Sharma". Keeps one copy: of a name written twice back to back, or twice with
   * a space when it has more than one word ("Ali Ali" stays).
   */
  function undouble(name) {
    const half = name.length / 2;
    if (Number.isInteger(half) && half >= 2 && name.slice(0, half) === name.slice(half)) return name.slice(0, half);
    const spaced = /^(\S+(?: \S+)+) \1$/.exec(name);
    return spaced ? spaced[1] : name;
  }

  /** Whether a label means the user ("You"). */
  function isSelfLabel(name) {
    return SELF_LABELS.has(String(name || '').trim().toLowerCase());
  }

  /** "/abc-defg-hij" (a Meet call) → "abc-defg-hij"; anything else → null. */
  function meetingCode(pathname) {
    const match = /^\/([a-z]{3}-[a-z]{4}-[a-z]{3})(?:$|[/?#])/.exec(String(pathname || ''));
    return match ? match[1] : null;
  }

  /** The tab title without Meet's prefix, unless it's just the meeting code. */
  function meetingTitle(documentTitle, code) {
    const title = String(documentTitle || '').replace(/^\s*Meet\s*[-–—:]\s*/i, '').trim();
    if (!title || title === code || /^google meet$/i.test(title) || /^meet$/i.test(title)) return null;
    return title.length <= 200 ? title : title.slice(0, 200);
  }

  /**
   * Turns bursts of activity on a participant's tile (Meet animates a speaking tile: its audio
   * bars and outline change many times a second) into speaking on/off events.
   * - on: at least `minHits` bits of activity within `window` ms; starts at the first of them.
   * - off: no activity for `quiet` ms; ends just after the last one.
   */
  class SpeakingTracker {
    constructor({ minHits = 2, window = 600, quiet = 800 } = {}) {
      this.minHits = minHits;
      this.window = window;
      this.quiet = quiet;
      this.people = new Map(); // id → { name, hits: number[], on: boolean, last: number }
    }

    activity(id, name, now) {
      if (!id) return;
      const person = this.people.get(id) || { name: '', hits: [], on: false, last: 0 };
      if (name) person.name = name;
      person.hits.push(now);
      if (person.hits.length > 12) person.hits.shift();
      person.last = now;
      this.people.set(id, person);
    }

    /** Speaking events since the last tick: [{ id, name, on, at }]. */
    tick(now) {
      const events = [];
      for (const [id, person] of this.people) {
        if (!person.on) {
          const recent = person.hits.filter((t) => now - t <= this.window);
          if (recent.length >= this.minHits) {
            person.on = true;
            events.push({ id, name: person.name, on: true, at: recent[0] });
          }
        } else if (now - person.last > this.quiet) {
          person.on = false;
          person.hits = [];
          events.push({ id, name: person.name, on: false, at: person.last + 100 });
        }
      }
      return events;
    }

    /** Ends everyone's speaking (leaving the call): their off events. */
    stopAll(now) {
      const events = [];
      for (const [id, person] of this.people) {
        if (person.on) events.push({ id, name: person.name, on: false, at: Math.min(now, person.last + 100) });
        person.on = false;
        person.hits = [];
      }
      return events;
    }

    get speakingNow() {
      return [...this.people.values()].filter((p) => p.on).map((p) => p.name).filter(Boolean);
    }
  }

  /**
   * Whether the user is in a call, steadied. Meet's participant tiles drop out of the page for a few
   * seconds at a time (sharing a screen, switching layouts, a hidden tab), and a real call on
   * 2026-12-19 was reported as left and rejoined every few seconds. So a call starts when tiles show
   * on a meeting page, and ends when the page leaves the meeting or after `grace` ms without tiles
   * while the tab is in view. A hidden tab (the user watching Panda's window instead) has no tiles
   * at all, since Chrome stops drawing them, and that isn't leaving: 0.1.4 ended calls that way
   * and the people in them lost their names.
   */
  class CallPresence {
    constructor({ grace = 15000 } = {}) {
      this.grace = grace;
      this.inCall = false;
      this.missingSince = null;
      /** Tiles are missing right now, though the call isn't over: keep the last list of people. */
      this.unsure = false;
    }

    /** onCallPage: the URL is a meeting's; tilesShown: someone's tile is on the page;
     *  hidden: the tab is out of view. Returns 'joined', 'left' or null (no change). */
    update({ onCallPage, tilesShown, hidden = false }, now) {
      if (!this.inCall) {
        if (!onCallPage || !tilesShown) return null;
        this.inCall = true;
        this.missingSince = null;
        this.unsure = false;
        return 'joined';
      }
      if (!onCallPage) return this.leave();
      if (tilesShown) {
        this.missingSince = null;
        this.unsure = false;
        return null;
      }
      this.unsure = true;
      if (hidden) {
        this.missingSince = null;
        return null;
      }
      if (this.missingSince === null) this.missingSince = now;
      return now - this.missingSince >= this.grace ? this.leave() : null;
    }

    leave() {
      const was = this.inCall;
      this.inCall = false;
      this.missingSince = null;
      this.unsure = false;
      return was ? 'left' : null;
    }
  }

  return { cleanName, isSelfLabel, meetingCode, meetingTitle, SpeakingTracker, CallPresence };
})();

if (typeof module !== 'undefined') module.exports = PandaCore;
