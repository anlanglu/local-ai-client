// Local AI resumable chat (opt-in), part of the local-ai-session-headers plugin.
//
// Off by default. `/resumable on` makes the host run each chat reply as a
// "resumable job": if your connection drops (laptop asleep, network blip) the
// reply keeps being written on the host and OpenCode reattaches to it when it
// retries, instead of starting the reply over. Nothing about OpenCode's config
// changes: the switch is a small state file, ~/.local_ai/client-state.json.
//
//   /resumable on | off | status   turn it on or off (off = exactly as before)
//   /background                    "I am stepping away": the reply being
//                                  written finishes on the host even if you do
//                                  not come back within 2 minutes
//   Esc                            stops the reply on the host at once
//
// Intent is never guessed from a closed connection: Esc is seen as OpenCode's
// own `session.execution.interrupted` event (reason "user") and sent to the host
// as an explicit cancel. A drop with neither signal gets the host's 2-minute
// reconnect window, then the job is cancelled and its memory freed.
//
// While on, each primary model request carries `x-local-ai-resume: auto`; the host
// derives the retry key from the session id header and the request body, so a
// retry of the same request reattaches and the next step of the turn does not.
// A host that does not know the header ignores it.
//
// OpenCode 2.4 gives server plugins no quiet way to talk to the user, but the
// message of an error thrown by a command is shown in the conversation, so the
// commands confirm that way (it looks like an error banner; nothing is wrong).
//
// The Local AI installer replaces __LOCAL_AI_BASE__ and __LOCAL_AI_KEY__ when it writes
// this file. Left in place, the commands say so and the header is not sent.
import { existsSync, lstatSync, mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const BASE = "__LOCAL_AI_BASE__"; // e.g. https://host.tailnet.ts.net
const KEY = "__LOCAL_AI_KEY__";   // your mtr_... API key
// The data folder: ~/.local_ai since the rename (2026-12-22), ~/.mtplx before. The installer
// moves it and leaves ~/.mtplx as a link; one it could not move is used where it is.
const DATA_DIR = (() => {
  const now = path.join(os.homedir(), ".local_ai"), old = path.join(os.homedir(), ".mtplx");
  try { if (!existsSync(now) && lstatSync(old).isDirectory()) return old; } catch {}
  return now;
})();
const STATE_FILE = path.join(DATA_DIR, "client-state.json");

const configured = () => !BASE.includes("__LOCAL_AI_") && !KEY.includes("__LOCAL_AI_");

function readState() {
  try {
    return JSON.parse(readFileSync(STATE_FILE, "utf8")) || {};
  } catch {
    return {};
  }
}

function writeResumable(on) {
  mkdirSync(path.dirname(STATE_FILE), { recursive: true });
  // temp + rename: another reader (the memory plugin, local-ai-assist) never sees it half written (H12).
  // They write this file too: it is written only if it did not change since it was read, else read
  // again, as the memory plugin's updateFile does (plausible list: a save between could be lost).
  for (let i = 0; i < 8; i++) {
    let text = "", mtime = -1;
    try {
      text = readFileSync(STATE_FILE, "utf8");
      mtime = statSync(STATE_FILE).mtimeMs;
    } catch {}
    let state = {};
    try {
      state = JSON.parse(text || "{}") || {};
    } catch {}
    state.resumable = on;
    const tmp = `${STATE_FILE}.tmp-${process.pid}`;
    writeFileSync(tmp, JSON.stringify(state, null, 2) + "\n", { mode: 0o600 });
    let now = -1;
    try {
      now = statSync(STATE_FILE).mtimeMs;
    } catch {}
    if (now === mtime) {
      renameSync(tmp, STATE_FILE);
      return;
    }
    rmSync(tmp, { force: true });
  }
  throw new Error("the settings file kept changing; try again");
}

const isOn = () => readState().resumable === true;

// POST /v1/chat/jobs/<action> {session} -> the job ids it touched.
async function control(action, session) {
  const res = await fetch(`${BASE}/v1/chat/jobs/${action}`, {
    method: "POST",
    headers: { Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify({ session }),
    signal: AbortSignal.timeout(15000),
  });
  if (!res.ok) throw new Error(`the host answered HTTP ${res.status}`);
  const body = await res.json();
  return Array.isArray(body.jobs) ? body.jobs : [];
}

const say = (text) => {
  throw new Error("[local-ai] " + text);
};

// The rename (2026-12-23): the providers mtplx-* became local-ai-*. A session whose model was
// picked by hand still names the old provider, and OpenCode answers "Model unavailable" for it
// (it never reaches the host, so the router's old-name handling can't help). When OpenCode
// starts, move each such session to the same model under its new name. The same happens to one on a
// model the host has retired, once --update has taken it out of the config: it moves to the model
// that answers for it on the host (RETIRED_TO in the router). Sessions on the default model, or on
// another provider, are left alone; once moved, a session is never touched again.
const MISTRAL = { providerID: "local-ai-mistral5u", id: "local-ai-mistral-5-nano-95b-a7b-openuncensored" };
const QWEN = { providerID: "local-ai-qwen4ou8", id: "local-ai-qwen4-35b-a3b-openuncensored-8bit" };
const GLIMMER = { providerID: "local-ai-glimmerou", id: "local-ai-muse-glimmer-1.5-30b-openuncensored" };
const RETIRED = {
  "local-ai-qwen48": MISTRAL, "local-ai-glimmer": GLIMMER,          // 2026-12-26
  "local-ai-qwen4": MISTRAL, "local-ai-qwen4ou": QWEN,
  "local-ai-inkling": MISTRAL, "local-ai-gemma4": MISTRAL, "local-ai-gemma4u": QWEN,
};
export async function moveOldSessions(ctx, providerIDs) {
  const s = ctx && ctx.session;
  if (!s || typeof s.list !== "function" || typeof s.switchModel !== "function") return 0;
  const known = new Set(providerIDs);
  const renamed = (v) => (typeof v === "string" && v.startsWith("mtplx-") ? "local-ai-" + v.slice(6) : v);
  let cursor;
  let moved = 0;
  for (let page = 0; page < 100; page++) {
    const res = await s.list(cursor ? { cursor, limit: 100 } : { limit: 100 });
    const list = (res && res.data) || [];
    for (const info of list) {
      const m = info && info.model;
      if (!m || typeof m.providerID !== "string") continue;
      const now = renamed(m.providerID);
      const next = Object.prototype.hasOwnProperty.call(RETIRED, now) ? RETIRED[now] : null;
      if (now === m.providerID && !next) continue;
      const model = next ? { ...next } : { id: renamed(m.id), providerID: now };
      if (!known.has(model.providerID)) continue;
      if (m.variant && !next) model.variant = m.variant;
      try {
        await s.switchModel({ sessionID: info.id, model });
        moved++;
      } catch {}
    }
    cursor = res && res.cursor && res.cursor.next;
    if (!cursor || !list.length) break;
  }
  return moved;
}

export async function setupResumable(ctx, providerIDs) {
  // 0. Sessions still on an old or retired provider (see moveOldSessions); in the background.
  moveOldSessions(ctx, providerIDs).catch(() => {});

  // 1. Ask the host for a resumable job on every primary chat request.
  const header = (event) => {
    if (event.kind === "primary" && configured() && isOn()) {
      event.headers["x-local-ai-resume"] = "auto";
    }
  };
  for (const providerID of providerIDs) {
    await ctx.session.hook("model.request", header, { providerID });
  }

  // 2. Esc: OpenCode reports the interrupt with reason "user"; tell the host
  //    explicitly so it does not have to guess from the closed connection.
  (async () => {
    try {
      for await (const event of ctx.event.subscribe()) {
        if (
          event.type === "session.execution.interrupted" &&
          event.data?.reason === "user" &&
          event.data?.sessionID &&
          configured() &&
          isOn()
        ) {
          control("cancel", event.data.sessionID).catch(() => {});
        }
      }
    } catch {
      // the event stream ended; the commands and the header still work
    }
  })();

  // 3. Commands (they run in the plugin; no model request is made).
  await ctx.command.transform((editor) => {
    editor.add({
      name: "resumable",
      description: "on | off | status: keep replies alive on the host if your connection drops",
      execute: async ({ prompt }) => {
        const arg = String(prompt?.text ?? "").trim().toLowerCase();
        if (!configured()) {
          say("resumable chat is not set up: run the Local AI client installer again (it fills in this host's address and your key).");
        }
        if (arg === "on") {
          writeResumable(true);
          say(
            "resumable chat is ON. If your connection drops, the reply keeps being written on the host and OpenCode picks it up when it reconnects. " +
              "Esc stops it at once. /background keeps it going while you are away. The host keeps the (locked) reply for up to 2 hours. /resumable off turns this off.",
          );
        }
        if (arg === "off") {
          writeResumable(false);
          say("resumable chat is OFF: replies behave exactly as before.");
        }
        if (arg === "" || arg === "status") {
          say(`resumable chat is ${isOn() ? "ON" : "OFF"}. Use /resumable on or /resumable off.`);
        }
        say(`unknown option "${arg}". Use /resumable on, /resumable off or /resumable status.`);
      },
    });
    editor.add({
      name: "background",
      description: "let the reply being written finish on the host while you are away",
      execute: async ({ sessionID }) => {
        if (!configured()) say("not set up: run the Local AI client installer again.");
        if (!isOn()) say("turn resumable chat on first with /resumable on.");
        let jobs;
        try {
          jobs = await control("background", sessionID);
        } catch (e) {
          say(`could not reach the host (${String(e.message || e).slice(0, 120)}).`);
        }
        if (jobs.length === 0) {
          say("nothing to keep: no reply is being written for this session right now.");
        }
        say(
          "OK. This reply will finish on the host even if you are away for more than 2 minutes. " +
            "OpenCode picks it up when it reconnects (the host keeps the locked reply for up to 2 hours).",
        );
      },
    });
  });
}
