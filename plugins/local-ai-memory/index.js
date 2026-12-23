// Local AI memory (opt-in): things you ask the agent to remember, kept on YOUR machine.
//
// Off by default. `/memory on` (then restart OpenCode) gives the agent four tools:
//
//   memory_recall   once, before its first reply in a conversation: your short profile
//                   and the names of your project notes
//   memory_search   the project notes that match a task, only when it is related
//   memory_save     add a fact: when you ask it to remember something, and on its own when
//                   it learns something lasting about you or a project (it tells you in one
//                   line each time, so you can say "forget that")
//   memory_forget   remove a fact or a whole note
//   memory_history  the lines a tidy took out of a note, word for word (memory_search covers them too)
//
// Where memory lives: plain files you can edit by hand, ~/.local_ai/memory/profile.md and
// ~/.local_ai/memory/notes/<name>.md on this computer, or on your home base after
// `/memory home https://<machine>.<tailnet>.ts.net` (saved in ~/.local_ai/client-state.json).
// A home base is set up separately, with local-ai-homebase-install.sh on an always-on Mac;
// this plugin only talks to it. The shared host never stores memory: a note reaches it
// only inside a chat, like anything you type, and it is gone when the request ends.
//
// Speed rule: memory_recall's answer becomes part of the conversation, so the profile a
// conversation started with stays the same until it ends and the host keeps reusing its
// prompt cache. memory_save changes therefore apply from the next conversation.
//
// The home base is asked with a code made from your key (SHA-256 of "mtplx-home:" + key),
// never the key itself, so your key still goes only to the shared host. It is not the plain
// hash of the key, because the host stores that, and a home base may be on the internet. The Local AI installer fills in KEY below
// (it is only needed for a home base; memory on this computer works without it).
import { createHash } from "node:crypto";
import { existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

import { Plugin } from "@opencode/plugin";

const KEY = "__LOCAL_AI_KEY__"; // your mtr_... key (only its hash leaves this computer)
// The data folder: ~/.local_ai since the rename (2026-12-22), ~/.mtplx before. The installer
// moves it and leaves ~/.mtplx as a link; one it could not move is used where it is.
const DATA_DIR = (() => {
  const now = path.join(os.homedir(), ".local_ai"), old = path.join(os.homedir(), ".mtplx");
  try { if (!existsSync(now) && lstatSync(old).isDirectory()) return old; } catch {}
  return now;
})();
const STATE_FILE = path.join(DATA_DIR, "client-state.json");
const MEM_DIR = path.join(DATA_DIR, "memory");
const NOTES_DIR = path.join(MEM_DIR, "notes");
const PROFILE_FILE = path.join(MEM_DIR, "profile.md");
// A note's history: the lines the home base tidied out of it, word for word and dated (local-ai-assist.py history_*).
// Read with memory_history; memory_search also shows its lines that match. Memory on this computer has no model to
// tidy with (the agent tidies a full note itself), so it only reads a history someone left in HISTORY_DIR.
const HISTORY_DIR = path.join(MEM_DIR, "history");
const PROFILE_SLUG = "_profile";
const PROFILE_MAX = 1600; // characters, about 400 tokens: under 1% of a typical request
const NOTE_MAX = 4000;
const SECRET = /mtr_[A-Za-z0-9_-]{8,}|sk-[A-Za-z0-9_-]{16,}|ghp_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY|\b(password|passwd|passcode|pin)\s*[:=]/i;

function readState() {
  try {
    return JSON.parse(readFileSync(STATE_FILE, "utf8")) || {};
  } catch {
    return {};
  }
}
function writeState(change) {
  // whole file at once (temp + rename): a reader never sees it half written (audit 2026-12-11, H12)
  updateFile(STATE_FILE, (text) => {
    let state = {};
    try {
      state = JSON.parse(text || "{}") || {};
    } catch {}
    return JSON.stringify(Object.assign(state, change), null, 2) + "\n";
  });
}
const memoryOn = () => readState().memory === true;
const homeBase = () => {
  const u = String(readState().homeBase || "").trim().replace(/\/+$/, "");
  return /^https?:\/\/[^\s/]+$/i.test(u) ? u : "";
};
const homeToken = () => createHash("sha256").update("mtplx-home:" + KEY).digest("hex");
const keySet = () => !KEY.includes("__LOCAL_AI_");

// ------------------------------------------------------------------ note format
// A note file: "# Title" on the first line, a blank line, then short facts ("- ...").
// The same format is used by the home base (local-ai-assist.py) and the chat page.

// "con", "nul", ... name devices on Windows, not files: the same rule as local-ai-assist.py (audit H13)
const WIN_RESERVED = /^(con|prn|aux|nul|com[0-9\u00b9\u00b2\u00b3]|lpt[0-9\u00b9\u00b2\u00b3])(\.|$)/i;
function slugify(title) {
  let s = String(title || "")
    .normalize("NFKC")
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 60)
    .replace(/-+$/, "");
  if (process.platform === "win32" && WIN_RESERVED.test(s)) s += "-note";
  return s || "note";
}
function parseNote(slug, text) {
  const lines = String(text || "").replace(/\r\n/g, "\n").split("\n");
  let title = slug;
  if (lines[0] && lines[0].startsWith("# ")) {
    title = lines.shift().slice(2).trim() || slug;
    while (lines.length && !lines[0].trim()) lines.shift();
  }
  return { slug, title, text: lines.join("\n").trim() };
}
const noteFile = (n) => `# ${n.title}\n\n${n.text.trim()}\n`;
// A save skips a fact that is already a line ("- fact", ignoring case and spacing).
const hasFact = (text, fact) =>
  String(text || "").split("\n").some((l) => l.replace(/\s+/g, " ").trim().toLowerCase() === `- ${fact}`.toLowerCase());

// Words for matching: Latin words of 3+ letters (a few common ones dropped) and
// pairs of neighbouring CJK characters. Title words count three times.
const STOP = new Set("the and for with that this from have what your about into when where which will would could should there their them they then than been were are was our you its not but can how why who all any some just also more most very much".split(" "));
function tokens(text) {
  const out = new Set();
  const s = String(text || "").normalize("NFKC").toLowerCase();
  for (const w of s.match(/[\p{L}\p{N}]+/gu) || []) {
    if (/\p{Script=Han}|\p{Script=Hiragana}|\p{Script=Katakana}|\p{Script=Hangul}/u.test(w)) {
      const chars = [...w];
      if (chars.length === 1) out.add(chars[0]);
      for (let i = 0; i + 1 < chars.length; i++) out.add(chars[i] + chars[i + 1]);
    } else if (w.length >= 3 && !STOP.has(w)) out.add(w);
  }
  return out;
}
function score(query, note) {
  const q = tokens(query);
  const t = tokens(note.title), b = tokens(note.text);
  let n = 0;
  for (const w of q) n += (t.has(w) ? 3 : 0) + (b.has(w) ? 1 : 0);
  return n;
}

// ------------------------------------------------------------------ local store

function readProfile() {
  try {
    return readFileSync(PROFILE_FILE, "utf8").trim();
  } catch {
    return "";
  }
}
function atomicWrite(file, text) {
  mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.tmp-${process.pid}`;
  writeFileSync(tmp, text, { mode: 0o600 });
  renameSync(tmp, file);
}
// Read, change and write a file the home base may write at the same moment. Node cannot take its
// file lock (flock), so: write only if the file did not change since it was read, else start over
// (audit H12: a fact saved here and one saved from the chat page could lose one of the two).
// true: written; false: `change` wanted no write; "busy": it lost every race, nothing was written
// (that was false too, and save/forget then reported what the last try meant to do: review Q23).
function updateFile(file, change) {
  for (let i = 0; i < 8; i++) {
    let text = "", mtime = -1;
    try {
      text = readFileSync(file, "utf8");
      mtime = statSync(file).mtimeMs;
    } catch {}
    const next = change(text);
    if (next === null || next === undefined) return false;
    mkdirSync(path.dirname(file), { recursive: true });
    const tmp = `${file}.tmp-${process.pid}`;
    writeFileSync(tmp, next, { mode: 0o600 });
    let now = -1;
    try {
      now = statSync(file).mtimeMs;
    } catch {}
    if (now === mtime) {
      renameSync(tmp, file);
      return true;
    }
    rmSync(tmp, { force: true });
  }
  return "busy";
}
function listNotes() {
  let names = [];
  try {
    names = readdirSync(NOTES_DIR).filter((f) => f.endsWith(".md") && !f.startsWith("."));
  } catch {
    return [];
  }
  return names
    .map((f) => {
      const slug = f.slice(0, -3);
      try {
        const file = path.join(NOTES_DIR, f);
        return { ...parseNote(slug, readFileSync(file, "utf8")), updated: statSync(file).mtimeMs };
      } catch {
        return null;
      }
    })
    .filter(Boolean)
    .sort((a, b) => a.title.localeCompare(b.title));
}
function findNote(notes, name) {
  const slug = slugify(name);
  const low = String(name || "").trim().toLowerCase();
  return notes.find((n) => n.slug === slug) || notes.find((n) => n.title.toLowerCase() === low) || null;
}

// The lines a new version of a fact takes the place of (`replaces`): each with those words, ignoring case,
// but not one that already says the fact. Words under 3 letters (2 CJK) replace nothing. The home base
// (replace_lines) and the chat page (memReplace) keep the same rule (2026-12-18: an agent saved a new copy of a
// running list each day until its note was full, and the newest wasn't saved).
function replaceLines(text, fact, replaces) {
  const r = String(replaces || "").replace(/\s+/g, " ").trim().toLowerCase();
  if (Array.from(r).length < (/[\u3000-\u9fff\uac00-\ud7af]/.test(r) ? 2 : 3)) return { rest: String(text || "").trim(), gone: [] };
  const want = `- ${fact}`.replace(/\s+/g, " ").trim().toLowerCase();
  const keep = [], gone = [];
  for (const l of String(text || "").split("\n")) {
    const flat = l.replace(/\s+/g, " ").toLowerCase();
    if (flat.includes(r) && flat.trim() !== want) gone.push(l); else keep.push(l);
  }
  return { rest: keep.join("\n").trim(), gone };
}

function historyLines(text) {
  return String(text || "").split("\n").filter((l) => l.startsWith("- ") || l.startsWith("## Moved out on "));
}
const local = {
  async all() {
    const history = {};
    let files = [];
    try { files = readdirSync(HISTORY_DIR).filter((f) => f.endsWith(".md") && !f.startsWith(".")); } catch {}
    for (const f of files) {
      let text = "";
      try { text = readFileSync(path.join(HISTORY_DIR, f), "utf8"); } catch { continue; }
      const lines = text.split("\n").filter((l) => l.startsWith("- ")).length;
      if (lines) history[f.slice(0, -3)] = { lines };
    }
    return { profile: readProfile(), notes: listNotes(), history };
  },
  async history(slug) {
    try { return readFileSync(path.join(HISTORY_DIR, `${slug}.md`), "utf8").trim(); } catch { return ""; }
  },
  // each change re-reads the file it writes, and retries if the home base changed it meanwhile (H12)
  async save(fact, note, replaces) {
    let out = null;
    if (!note) {
      if (updateFile(PROFILE_FILE, (raw) => {
        const cur = String(raw || "").trim();
        const { rest, gone } = replaceLines(cur, fact, replaces);
        const base = { ok: true, where: "your profile", ...(gone.length ? { replaced: gone } : {}) };
        if (hasFact(rest, fact)) { out = { ...base, already: true }; return gone.length ? (rest ? rest + "\n" : "") : null; }
        const next = (rest ? rest + "\n" : "") + `- ${fact}`;
        if (next.length > PROFILE_MAX) { out = { ok: false, full: "profile", size: cur.length, max: PROFILE_MAX }; return null; }
        out = base;
        return next + "\n";
      }) === "busy") return { ok: false, busy: true };
      return out || { ok: false, busy: true };
    }
    const found = findNote(listNotes(), note);
    const slug = found ? found.slug : slugify(note);
    const file = path.join(NOTES_DIR, `${slug}.md`);
    // one line, as the home base and the chat page keep a title: a newline put the rest in the body
    if (updateFile(file, (raw) => {
      const n = raw ? parseNote(slug, raw) : (found || { slug, title: String(note).replace(/\s+/g, " ").trim().slice(0, 80), text: "" });
      const { rest, gone } = replaceLines(n.text, fact, replaces);
      const base = { ok: true, where: `the note "${n.title}"`, ...(gone.length ? { replaced: gone } : {}) };
      if (hasFact(rest, fact)) { out = { ...base, already: true }; return gone.length ? noteFile({ ...n, text: rest }) : null; }
      const text = (rest ? rest + "\n" : "") + `- ${fact}`;
      if (text.length > NOTE_MAX) { out = { ok: false, full: n.title, size: String(n.text || "").trim().length, max: NOTE_MAX }; return null; }
      out = base;
      return noteFile({ ...n, text });
    }) === "busy") return { ok: false, busy: true };
    return out || { ok: false, busy: true };
  },
  async forget(match, note) {
    const m = String(match || "").trim().toLowerCase();
    if (note) {
      const n = findNote(listNotes(), note);
      if (!n) return { removed: 0, missing: note };
      const file = path.join(NOTES_DIR, `${n.slug}.md`);
      if (!m) {
        rmSync(file, { force: true });
        return { removed: 1, deleted: n.title };
      }
      let removed = 0;
      if (updateFile(file, (raw) => {
        const cur = raw ? parseNote(n.slug, raw) : n;
        const keep = cur.text.split("\n").filter((l) => !l.toLowerCase().includes(m));
        removed = cur.text.split("\n").length - keep.length;
        return removed ? noteFile({ ...cur, text: keep.join("\n") }) : null;
      }) === "busy") return { removed: 0, busy: true };
      return { removed };
    }
    if (!m) return { removed: 0 };
    let removed = 0;
    if (updateFile(PROFILE_FILE, (raw) => {
      const lines = String(raw || "").trim().split("\n");
      const keep = lines.filter((l) => !l.toLowerCase().includes(m));
      removed = lines.length - keep.length;
      return removed ? keep.join("\n").trim() + "\n" : null;
    }) === "busy") return { removed: 0, busy: true };
    return { removed };
  },
};

// ------------------------------------------------------------------ home base store

async function hb(method, route, body) {
  if (!keySet()) throw new Error("the Local AI installer has not filled in your key: run it again");
  const res = await fetch(homeBase() + route, {
    method,
    headers: { Authorization: `Bearer ${homeToken()}`, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(8000),
  });
  if (res.status === 429) throw new Error("the home base locked out this computer for 15 minutes after wrong keys");
  if (res.status === 401 || res.status === 403) {
    const why = await res.json().catch(() => ({}));
    throw new Error(why?.update ? "the Local AI plugin is out of date: run the client installer with --update"
                                : "the home base did not accept this key");
  }
  if (!res.ok) throw new Error(`the home base answered HTTP ${res.status}`);
  return res.json();
}
const remote = {
  all: () => hb("GET", "/api/memory"),
  // an older home base ignores `replaces`: a plain save, as before
  save: (fact, note, replaces) => hb("POST", "/api/memory/save", { fact, note: note || "", ...(replaces ? { replaces } : {}) }),
  forget: (match, note) => hb("POST", "/api/memory/forget", { match: match || "", note: note || "" }),
  history: (slug) => hb("GET", `/api/memory/history/${encodeURIComponent(slug)}`).then((v) => v.text || "", () => ""),
};
const store = () => (homeBase() ? remote : local);
const where = () => (homeBase() ? `your home base (${homeBase()})` : "~/.local_ai/memory on this computer");

async function guarded(fn) {
  try {
    return await fn();
  } catch (e) {
    const why = String(e?.message || e).slice(0, 160);
    return {
      content: homeBase()
        ? `Memory is unavailable: ${why}. Carry on without it; do not retry in this conversation.`
        : `Memory is unavailable (${why}). Carry on without it.`,
    };
  }
}

const say = (text) => {
  // OpenCode 2.4 shows a command's thrown message in the conversation (error-styled)
  throw new Error("[local-ai] " + text);
};

// /memory home <address> | off: use a home base from this computer (any OS), or stop.
async function homeCommand(arg) {
  const url = String(arg || "").trim().replace(/\/+$/, "");
  if (!url) {
    say(
      homeBase()
        ? `this computer uses your home base at ${homeBase()}. /memory home off goes back to ~/.local_ai/memory on this computer.`
        : "memory is in ~/.local_ai/memory on this computer. To use your home base instead: /memory home https://<computer>.<tailnet>.ts.net"
    );
  }
  if (/^(off|none)$/i.test(url)) {
    writeState({ homeBase: "" });
    say("this computer no longer uses a home base: memory is in ~/.local_ai/memory again (what is on the home base stays there). Restart OpenCode to apply it.");
  }
  if (!/^https:\/\/[^\s/]+$/i.test(url)) say("give the address like https://<computer>.<tailnet>.ts.net");
  if (!keySet()) say("the Local AI installer has not filled in your key: run it again");
  let res, info;
  try {
    res = await fetch(url + "/api/info", {
      headers: { Authorization: `Bearer ${homeToken()}` },
      signal: AbortSignal.timeout(10000),
    });
    info = await res.json().catch(() => ({}));
  } catch (e) {
    say(`could not reach ${url} (${String(e?.message || e).slice(0, 100)}). Is this computer on the same tailnet as your home base, and is it on?`);
  }
  if (res.status === 429) say("that home base locked out this computer for 15 minutes after wrong keys");
  if (res.status === 401 || res.status === 403) {
    say(info?.update ? "that home base needs this plugin's latest version: run the client installer with --update"
                     : "that home base did not accept your key: it belongs to someone else, or it needs updating (run local-ai-homebase-install.sh on it again)");
  }
  if (!res.ok || info?.app !== "mtplx-home") say(`${url} is not a Local AI home base (it answered HTTP ${res.status})`);
  writeState({ homeBase: url });
  say(`this computer now uses your home base at ${url}. Restart OpenCode to apply it.${memoryOn() ? "" : " Memory itself is still off: /memory on."}`);
}

export default Plugin.define({
  id: "local-ai.memory",
  async setup(ctx) {
    await ctx.command.transform((editor) => {
      editor.add({
        name: "memory",
        description: "on | off | status | home <address>: let the agent remember things about you, kept on your machines",
        execute: async ({ prompt }) => {
          const words = String(prompt?.text ?? "").trim().split(/\s+/);
          const arg = (words[0] || "").toLowerCase();
          if (arg === "home") await homeCommand(words.slice(1).join(" "));
          if (arg === "on") {
            writeState({ memory: true });
            say(`memory is ON. Restart OpenCode to load the memory tools. It lives in ${where()}; the shared host never stores it.`);
          }
          if (arg === "off") {
            writeState({ memory: false });
            say("memory is OFF. Restart OpenCode and new conversations start without it. Nothing was deleted.");
          }
          if (arg === "" || arg === "status") {
            let detail = "";
            try {
              const m = await store().all();
              detail = ` Profile: ${m.profile.length} of ${PROFILE_MAX} characters; ${m.notes.length} project note(s).`;
            } catch (e) {
              detail = ` (${String(e?.message || e).slice(0, 120)})`;
            }
            say(`memory is ${memoryOn() ? "ON" : "OFF"}, in ${where()}.${detail} Use /memory on, /memory off or /memory home <address>.`);
          }
          say(`unknown option "${arg}". Use /memory on, /memory off, /memory status or /memory home <address>.`);
        },
      });
    });

    if (!memoryOn()) return; // off: no tools, so a conversation starts completely fresh

    await ctx.tool.transform((editor) => {
      editor.add({
        name: "memory_recall",
        options: { codemode: false }, // a normal tool call, not hidden behind Code Mode search
        description:
          "Load what the user asked you to remember about them: their short profile (who they are, how " +
          "they like answers) and the names of their saved project notes. Call it once, before your first " +
          "reply in a conversation, and not again in the same conversation. Use what it returns when it " +
          "helps; do not mention memory unless the user asks about it.",
        input: { type: "object", properties: {} },
        execute: async () =>
          guarded(async () => {
            const m = await store().all();
            const h = m.history || {};
            const notes = m.notes.length
              ? m.notes.map((n) => `- ${n.title}${h[n.slug] ? " (older lines in its history)" : ""}`).join("\n")
              : "(none)";
            const anyHistory = Object.keys(h).length;
            return {
              content:
                `The user's saved profile:\n${m.profile || "(nothing saved yet)"}\n` +
                (h[PROFILE_SLUG] ? "(Older lines of the profile are in its history.)\n" : "") +
                `\nNotes, one per topic (look one up with memory_search when a task is about it; save a fact ` +
                `about one of these topics to its note, by this exact name):\n${notes}\n\n` +
                (anyHistory ? "Notes are tidied when they get long: the lines taken out are kept word for word in " +
                  "the note's history. Before saying something wasn't saved or logged, look with memory_search " +
                  "(it searches histories too) or memory_history.\n\n" : "") +
                "When you learn something lasting about the user or one of their projects, save it with " +
                "memory_save and tell them in one short line. Facts saved during this conversation apply " +
                "from the next one.",
            };
          }),
      });
      editor.add({
        name: "memory_search",
        options: { codemode: false }, // a normal tool call, not hidden behind Code Mode search
        description:
          "Look up the user's saved project notes that match a topic, when the task is about an ongoing " +
          "project or something they asked you to remember. Returns at most 3 matching notes.",
        input: {
          type: "object",
          properties: { query: { type: "string", description: "Words that describe the project or topic." } },
          required: ["query"],
        },
        execute: async (input) =>
          guarded(async () => {
            const q = String(input?.query || "").trim();
            if (!q) return { content: "Give a few words to search for." };
            const m = await store().all();
            const h = m.history || {};
            const hits = m.notes
              .map((n) => ({ n, s: score(q, n) }))
              .filter((x) => x.s >= 2)
              .sort((a, b) => b.s - a.s)
              .slice(0, 3);
            // lines tidied out of a note still count: search every history (there are few) for the query's words
            const qt = tokens(q), older = [];
            const titles = Object.fromEntries(m.notes.map((n) => [n.slug, n.title]));
            for (const slug of Object.keys(h)) {
              const found = [];
              let when = "";
              for (const l of historyLines(await store().history(slug))) {
                if (l.startsWith("## ")) { when = l.slice(16).trim(); continue; }
                const lt = tokens(l);
                let k = 0;
                for (const w of qt) if (lt.has(w)) k++;
                if (k && (k >= 2 || qt.size === 1)) found.push(when ? `${l} (moved out ${when})` : l);
              }
              if (found.length) {
                older.push(`## Older lines of ${slug === PROFILE_SLUG ? "the profile" : `"${titles[slug] || slug}"`} ` +
                  `that match (from its history; ${found.length > 15 ? `newest 15 of ${found.length}` : found.length})\n` +
                  found.slice(-15).join("\n"));
              }
            }
            if (!hits.length && !older.length) return { content: `No saved note or note history matches "${q}".` };
            return {
              content: hits.map(({ n }) => `## ${n.title}\n${n.text || "(empty)"}` +
                (h[n.slug] ? `\n(Older lines of this note are in its history: memory_history "${n.title}".)` : ""))
                .concat(older).join("\n\n"),
            };
          }),
      });
      editor.add({
        name: "memory_save",
        options: { codemode: false }, // a normal tool call, not hidden behind Code Mode search
        description:
          "Save one short fact to the user's memory, for future conversations, in one of two places. Without " +
          "`note` it goes in their profile: only facts about the person themselves that a conversation on any " +
          "topic might need (who they are, the people and pets in their life, where they live, languages, " +
          "tastes, how they want you to work); every conversation reads it. With `note` it goes in that topic's " +
          "note: what belongs to one topic or project (its rules, targets, decisions, current plan), read only " +
          "when a task is about that topic, so keep each topic in one note, its rules above all: use the exact " +
          "name of a note memory_recall listed when one covers the topic (if several do, the broadest one, where " +
          "the topic's rules are), and make a new note only for a topic " +
          "none covers, named after the topic in a word or two (\"Garden\", \"Japan trip\"), never after one " +
          "fact, day or item, and never \"Profile\". If unsure, ask whether a conversation on another topic would " +
          "need it: if so, the profile; if not, the topic's note. Save when they ask you to remember something, " +
          "and also on your own when you learn something lasting. Do not save one-off requests, guesses or " +
          "things already saved; never " +
          "passwords, keys or other secrets. Memory is not a log: don't save day-by-day entries, running " +
          "totals or each update of a list or status (keep those in the project's files), only what lasts (a " +
          "target, a rule, a decision, the current plan). At most 2 saves per reply. Each time you save, tell the user in one short line what you " +
          "saved, so they can ask you to forget it. When something " +
          "saved has changed (a plan, a status, a list), don't save another copy: pass `replaces` with words " +
          "from the old line, and the new version takes its place. A note holds 4,000 characters, the profile " +
          "1,600. Saved facts apply from the next conversation.",
        input: {
          type: "object",
          properties: {
            fact: { type: "string", description: "One short fact, in plain words." },
            note: { type: "string", description: "The topic's note: the exact name of a listed note, or a new topic's name in a word or two. Omit for the profile." },
            replaces: {
              type: "string",
              description: "Words from an older saved line that this fact updates; every line with them is replaced (at least 3 letters).",
            },
          },
          required: ["fact"],
        },
        execute: async (input) =>
          guarded(async () => {
            const fact = String(input?.fact || "").replace(/\s+/g, " ").trim();
            const note = String(input?.note || "").trim();
            if (!fact) return { content: "Nothing to save." };
            if (fact.length > NOTE_MAX) return { content: `Not saved: that is longer than ${NOTE_MAX} characters, more than any note holds.` };
            if (SECRET.test(fact)) return { content: "Not saved: memory never keeps passwords, keys or other secrets." };
            const replaces = String(input?.replaces || "").trim().slice(0, 200);
            const r = await store().save(fact, note, replaces);
            const howFull = r.size != null ? ` (${r.size} of ${r.max} characters)` : "";
            if (!r.ok) {
              return {
                content: r.busy
                  ? "Not saved: memory was being changed elsewhere at the same moment. Try once more."
                  // the home base tidies a full note itself (with a model on the host); if that failed, or the
                  // memory is on this computer, the agent tidies it now: it can, in this same turn
                  : `Not saved: ${r.full === "profile" ? "the profile" : `the note "${r.full}"`} is full${howFull}` +
                    (r.tidy_error ? ` and tidying it automatically didn't work (${r.tidy_error})` : "") + ". Tidy it now, " +
                    "without asking: read it with memory_search, then save the new version with `replaces` set to " +
                    "words from out-of-date lines, or remove old or repeated lines with memory_forget, and save again" +
                    (r.full === "profile" ? " (or save it in a project note)." : "."),
              };
            }
            const n = (r.replaced || []).length;
            const swapped = n ? ` It replaced ${n} older line${n > 1 ? "s" : ""}: ${r.replaced.map((l) => l.replace(/^-\s*/, "")).join(" | ")}.` : "";
            const tidied = (r.tidied ? ` The note was full, so it was tidied first (${r.tidied.size} to ${r.tidied.to} characters)` +
              (r.tidied.moved ? `; the ${r.tidied.moved} line(s) taken out are kept word for word in its history (memory_history).` : ".") : "") +
              (r.tidying ? " The note is getting long, so it is being tidied now; lines taken out go to its history (memory_history)." : "");
            if (r.already && !n) return { content: `That is already saved in ${r.where}; nothing changed.` };
            return {
              content:
                `Saved to ${r.where}.${swapped}${tidied} Tell the user in one short line what you saved (they can ask you to ` +
                "forget it). It applies from the next conversation.",
            };
          }),
      });
      editor.add({
        name: "memory_forget",
        options: { codemode: false }, // a normal tool call, not hidden behind Code Mode search
        description:
          "Remove facts from the user's memory when they ask you to forget something: every line containing " +
          "`match`, from their profile or from `note`. With `note` and no `match`, delete that whole note.",
        input: {
          type: "object",
          properties: {
            match: { type: "string", description: "Words that appear in the fact(s) to remove." },
            note: { type: "string", description: "Project note to change or delete. Omit for the profile." },
          },
        },
        execute: async (input) =>
          guarded(async () => {
            const r = await store().forget(String(input?.match || ""), String(input?.note || ""));
            if (r.missing) return { content: `There is no note called "${r.missing}".` };
            if (r.deleted) return { content: `Deleted the note "${r.deleted}".` };
            if (r.busy) return { content: "Not removed: memory was being changed elsewhere at the same moment. Try once more." };
            const fromHistory = r.history_removed ? ` Also removed ${r.history_removed} line(s) from its history.` : "";
            return { content: r.removed || r.history_removed ? `Removed ${r.removed || 0} line(s).${fromHistory}` : "Nothing matched, so nothing was removed." };
          }),
      });
      editor.add({
        name: "memory_history",
        options: { codemode: false }, // a normal tool call, not hidden behind Code Mode search
        description:
          "Read the history of one of the user's notes (or of their profile): the lines taken out of it when it " +
          "was tidied, word for word, under the date they were moved. Use it before saying something wasn't saved " +
          "or logged, or when the user asks about something older than what the note holds now.",
        input: {
          type: "object",
          properties: {
            note: { type: "string", description: "The note's name. Omit for the profile." },
            query: { type: "string", description: "Optional words: only lines with them are returned." },
          },
        },
        execute: async (input) =>
          guarded(async () => {
            const name = String(input?.note || "").trim();
            const m = await store().all();
            const n = name ? findNote(m.notes, name) : null;
            if (name && !n) return { content: `There is no note called "${name}".` };
            const slug = n ? n.slug : PROFILE_SLUG, label = n ? `the note "${n.title}"` : "the profile";
            const text = (m.history || {})[slug] ? await store().history(slug) : "";
            if (!text) return { content: `${label[0].toUpperCase() + label.slice(1)} has no history: nothing has been tidied out of it.` };
            const q = tokens(String(input?.query || ""));
            if (!q.size) return { content: text.slice(-30000) };
            let when = "";
            const out = [];
            for (const l of historyLines(text)) {
              if (l.startsWith("## ")) { when = l.slice(16).trim(); continue; }
              const lt = tokens(l);
              if ([...q].some((w) => lt.has(w))) out.push(when ? `${l} (moved out ${when})` : l);
            }
            return { content: out.length ? `Lines in the history of ${label} that match:\n${out.join("\n")}`
                                        : `No line in the history of ${label} matches; it has ${historyLines(text).filter((l) => l.startsWith("- ")).length} lines in all.` };
          }),
      });
    });
  },
});
