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

  // MARK: - Zoom

  /** "/wc/93112345678/join" or "/wc/join/93112345678" → the meeting number; anything else → null. */
  function zoomCode(pathname) {
    const match = /\/wc\/(?:join\/)?(\d{9,12})(?:\/|$)/.exec(String(pathname || ''));
    return match ? match[1] : null;
  }

  // MARK: - Zoom's and Teams' words, in any language (call-words.js)

  const words = () => (typeof PandaWords === 'undefined' ? require('./call-words.js') : PandaWords);

  /** How call-words.js writes a word: lower case, no left-to-right marks, any number as "#". */
  function normal(text) {
    return String(text || '').normalize('NFC').replace(/[\u200e\u200f\u202a-\u202c\u2066-\u2069]/g, '')
      .replace(/\u00a0/g, ' ').trim().toLowerCase().replace(/\p{Nd}+/gu, '#');
  }

  /**
   * "Sneha Mishra (Host, me)" → the name and what the brackets at its end say, or null. Short
   * capitals are neither app's: "Anna (EU)" isn't Portuguese for "Anna (me)".
   */
  function bracketed(text) {
    const match = /^(.*\S)\s*[(（]([^()（）]+)[)）]$/.exec(text);
    if (!match || /^\s*[A-Z]{2,3}\s*$/.test(match[2])) return null;
    return { name: match[1], words: match[2].split(/[,，、]/).map(normal) };
  }

  /**
   * A participants-list row's label, "Sneha Mishra (Host, me),computer audio muted,video off", or
   * just the name. "Anna (EU)" keeps its brackets: only Zoom's own tags are taken off.
   */
  function zoomRow(label) {
    let text = String(label || '').replace(/\s+/g, ' ').trim();
    text = text.replace(/\s*,\s*(?:(?:computer|phone) audio|no audio|video) .*$/i, '');
    const { me, roles } = words().zoom;
    const tagged = bracketed(text);
    const ours = tagged !== null && tagged.words.every((word) => me.has(word) || roles.has(word));
    return { name: cleanName(ours ? tagged.name : text), self: ours && tagged.words.some((word) => me.has(word)) };
  }

  /** How many are in the call, from the Participants button's number or a label with it, or null. */
  function zoomCount(label) {
    const text = String(label || '').trim();
    const match = /^(\d+)$|(\d+)\]?\s*partic|^participants \((\d+)\)/i.exec(text);
    return match ? Number(match[1] || match[2] || match[3]) : null;
  }

  /**
   * The list's names with people of the same name told apart: "riya", "Riya" → "Riya", "riya (2)".
   * Sorted within a name, so Zoom moving its rows around doesn't swap them.
   */
  function numbered(names) {
    const groups = new Map();
    for (const name of names) {
      const key = name.toLowerCase();
      groups.set(key, [...(groups.get(key) || []), name]);
    }
    return [...groups.values()].flatMap((same) => same.sort().map((name, i) => (i ? `${name} (${i + 1})` : name)));
  }

  /** Meet's People button, "People - 3 joined" → 3, or null. */
  function meetCount(label) {
    const match = /^people\b.*?(\d+)\s+joined/i.exec(String(label || ''));
    return match ? Number(match[1]) : null;
  }

  // MARK: - Teams

  /**
   * `label` without its last words when they're one of `set`, or null. Teams' Czech has a full stop
   * where a comma belongs, and its Thai only spaces.
   */
  function cut(label, set) {
    for (const marks of [/[,،、.]/g, /\s(?=[\u0e00-\u0e7f])/g]) {
      for (const { index } of [...label.matchAll(marks)].reverse()) {
        if (set.has(normal(label.slice(index + 1)))) return label.slice(0, index).replace(/[\s,،、]+$/, '');
      }
    }
    return null;
  }

  /** A name without what Teams says after it: "muted", "video is on", "(Guest)". */
  function teamsPerson(text) {
    const { states, menu, tags } = words().teams;
    let name = String(text || '').trim();
    for (let shorter; (shorter = cut(name, states) ?? cut(name, menu)) !== null;) name = shorter;
    for (let tag; (tag = bracketed(name)) && tags.has(tag.words.join(', '));) name = tag.name;
    return cleanName(name);
  }

  /** "Sharma, Riya, muted, video is on, has context menu" → "Sharma, Riya"; else ''. */
  function teamsName(label) {
    const name = cut(String(label || ''), words().teams.menu);
    return name === null ? '' : teamsPerson(name);
  }

  /** "Myself video, Sneha Mishra, Unmuted, Has context menu" → "Sneha Mishra"; else ''. */
  function teamsOwnName(label) {
    const { mine, states } = words().teams;
    const [first, ...rest] = String(label || '').split(/(?<=[,،、])/);
    if (!rest.length || !mine.has(normal(first.slice(0, -1)))) return '';
    // "Bad network connection indicator" comes before the name.
    while (rest.length && states.has(normal(rest[0].replace(/[,،、]$/, '')))) rest.shift();
    return teamsPerson(rest.join(''));
  }

  /**
   * "Community | Weekly sync | Microsoft Teams" → "Weekly sync": in the app (`inApp`) the first part
   * is the section that's open. A guest's page has the meeting alone. Teams' own names → null.
   */
  function teamsTitle(documentTitle, inApp = false) {
    const parts = String(documentTitle || '').replace(/^\(\d+\)\s*/, '').split(' | ').map((t) => t.trim())
      .filter((t) => t && !normal(t).includes('microsoft teams'));
    const title = parts[inApp || parts.length > 1 ? 1 : 0];
    return title && !words().teams.pages.has(normal(title)) ? title.slice(0, 200) : null;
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

  return { cleanName, isSelfLabel, meetingCode, meetingTitle, zoomCode, zoomRow, zoomCount, numbered, meetCount,
    teamsName, teamsPerson, teamsOwnName, teamsTitle, SpeakingTracker, CallPresence };
})();

if (typeof module !== 'undefined') module.exports = PandaCore;
