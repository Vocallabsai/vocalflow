'use strict';
// Panda for Google Meet: the pure parts of the content script (no DOM, no chrome.*), so they can
// be tested with `node --test extension/tests`. Loaded first; the other content scripts share
// this global scope (content scripts can't be ES modules) and use `PandaCore`.

const PandaCore = (() => {
  // "(You)" as Meet writes it after the user's own name, in the languages it's most used in.
  const YOU_MARK = /\s*\(\s*(you|vous|du|sie|tú|tu|ty|voi|jij|あなた|您|你|나|आप)\s*\)\s*$/i;
  // What Meet calls the user in captions instead of their name.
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

  /** Whether a caption's speaker label means the user ("You"). */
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
   * Meet's captions grow word by word (and get corrected) inside one block per speaker turn.
   * This commits a block's new text once it has stopped changing for `settle` ms, or when the
   * block disappears, as { name, text, start, end }.
   */
  class CaptionCommitter {
    constructor({ settle = 1500 } = {}) {
      this.settle = settle;
      this.blocks = new Map(); // key → { name, text, committed, start, changedAt }
    }

    /** blocks: [{ key, name, text }] currently shown. Returns captions ready to send. */
    update(blocks, now) {
      const out = [];
      const seen = new Set();
      for (const { key, name, text } of blocks) {
        if (!key) continue;
        seen.add(key);
        const clean = String(text || '').replace(/\s+/g, ' ').trim();
        let block = this.blocks.get(key);
        if (!block) {
          block = { name, text: '', committed: '', start: null, changedAt: now };
          this.blocks.set(key, block);
        }
        if (name) block.name = name;
        if (clean !== block.text) {
          block.text = clean;
          block.changedAt = now;
          if (block.start === null && clean.length > block.committed.length) block.start = now;
        }
        if (now - block.changedAt >= this.settle) this.commit(block, out);
      }
      for (const [key, block] of this.blocks) {
        if (!seen.has(key)) {
          this.commit(block, out);
          this.blocks.delete(key);
        }
      }
      return out;
    }

    /** Commits everything pending (leaving the call). */
    flush() {
      const out = [];
      for (const block of this.blocks.values()) this.commit(block, out);
      this.blocks.clear();
      return out;
    }

    commit(block, out) {
      if (block.start === null || !block.text || block.text === block.committed) return;
      // Only the new part when the block kept growing; all of it when Meet rewrote the start.
      const fresh = block.text.startsWith(block.committed) ? block.text.slice(block.committed.length) : block.text;
      const text = fresh.trim();
      if (text && block.name) out.push({ name: block.name, text, start: block.start, end: block.changedAt });
      block.committed = block.text;
      block.start = null;
    }
  }

  return { cleanName, isSelfLabel, meetingCode, meetingTitle, SpeakingTracker, CaptionCommitter };
})();

if (typeof module !== 'undefined') module.exports = PandaCore;
