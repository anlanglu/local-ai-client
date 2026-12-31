# Local AI Client — Install Guide

This repo contains the client installer scripts that point your local OpenCode
at the shared Local AI model router on the host MacBook. There are two installers:

| File | Platform |
|---|---|
| `local-ai-client-install.sh` | macOS and Linux (Linux: tested on Ubuntu 26.04 without Tailscale, `--skip-tailscale`; it installs `curl` and Tailscale with `sudo`) |
| `local-ai-client-install.ps1` | Windows |

The optional home base (memory, chats and schedules on one always-on computer of yours) has
its own installers: `local-ai-homebase-install.sh` (macOS and Linux) and `local-ai-homebase-install.ps1`
(Windows). See [MEMORY_AND_SCHEDULES.md](MEMORY_AND_SCHEDULES.md).

**Renamed 2026-12-23:** this was `mtplx-client`, with `mtplx-client-install.sh`, providers
`mtplx-*`, plugin folders `plugins/mtplx-*` and data in `~/.mtplx`. Running the new installer
(`--update` is enough) moves `~/.mtplx` to `~/.local_ai` and leaves a link, replaces the old
providers and plugin folders in your OpenCode config (your own providers and MCP servers stay),
and if you run a home base, its installer replaces the old launchd / systemd / Task Scheduler
job. An old config keeps working meanwhile: the host still answers the old names. The new
installer stops without changing anything if it meets a host from before the rename.

## What you get

Three local chat models run on the host via a FIFO RAM queue/router
(port 8100), exposed over Tailscale. You run your own OpenCode locally, so
only prompts and token streams cross the wire (~1.2 MB/s upload).

### Models

| Provider ID | Shown as | Model | Access |
|---|---|---|---|
| `local-ai-mistral5u` | Mistral 5 4-bit OU | Mistral 5 Nano 95B-A7B OpenUncensored (the default; MoE, experts in their native MXFP4) | restricted |
| `local-ai-qwen4ou8` | Qwen4 8-bit OU | Qwen4 35B-A3B OpenUncensored 8-bit | restricted |
| `local-ai-glimmerou` | Glimmer 16-bit OU | Muse Glimmer 1.5 30B OpenUncensored (full precision) | restricted |

The plain Qwen4 8-bit (`local-ai-qwen48`, the default until then) and Meta's own Muse Glimmer
(`local-ai-glimmer`) were retired on 2026-12-26, when Mistral 5 Nano became the default. Re-run the
installer with `--update`: it drops them from OpenCode, sets the default to Mistral, and OpenCode
sessions still on a retired model move to its successor. Until then the host answers
`local-ai-qwen48` with Mistral and `local-ai-glimmer` with `local-ai-glimmerou`. Models retired
earlier are answered the same way: Inkling, Gemma 4 31B and the 6-bit Qwen4 by Mistral, Gemma 4 26B
Uncensored and the 6-bit OpenUncensored Qwen4 by `local-ai-qwen4ou8`.

The installer only writes the models your key may use (the host's `/v1/models`
answers with exactly those). A *restricted* model needs your key to be granted
that class; anyone else gets `403 model_not_allowed`. Older models (9B, 27B,
35B, Flash-Next, Sushi, Qwen4 Uncensored, 9B Uncensored) have been removed from
the host; `--update` deletes them from an old config.

### Media generation (runs on the host)

**Pictures** come from the host's ComfyUI kit (the `comfyui` MCP tools the installer
adds): text to image, edits, masks, upscaling and a `review_image` tool that has a host
vision model check a result. `comfy_upload` sends a local picture to it and
`comfy_download` saves results on your computer (`~/.local_ai/comfy-out/` by default). The
host's own image service (MiniMax H3-Image and Qwen Image behind `generate_image`,
`cancel_image`, `upscale_image` and the plugin's `review_image`) was **retired on
2026-12-19**; `--update` removes those tools, and an old install gets a message pointing
to ComfyUI if it still calls them.

**Video**: the plugin registers `generate_video` (MiniMax H3-Video) — the model runs **on
the host MacBook**, not on your machine. The plugin submits a job to the host's video
service over Tailscale, shows your queue position while you wait, and saves the MP4 to
`~/.local_ai/h3-video-mlx/out/` (`%USERPROFILE%\.local_ai\...` on Windows) — or anywhere else
you ask for ("save it to my Desktop" works: the tool accepts an output path). **A
5-second clip takes roughly 1.5–2.5 hours**, so only ask for one when you really want it
(and keep the session open, or re-check later with the job id shown in the tool output).
`generate_video` can animate a local keyframe image (as the first or last frame of the
clip). Completed clips also come down with a first-frame PNG you (or an agent with vision)
can look at without the MP4. **A video is a two-step decision**: `preview: true` gives a
~15–30 min draft on a half-size canvas (draft-grade sharpness by design — it's for
approving motion, composition and identity-in-motion). The intended gate order: a
keyframe made with the ComfyUI tools → ComfyUI's `review_image` on it → your OK on the
still → `comfy_download` it and pass it as the keyframe → preview → your OK on the motion
→ full render. Or say **"just run it"**: the agent then gates itself on the review's
verdict, fires the render, and reports back — the render runs on the host and survives
your session closing (check on it later with the job id). The H3 weights are gated
behind the MiniMax Community License (not usable in US/EU/UK/South Korea, and not for
improving other AI models). Use `--skip-image` / `-SkipImage` if you don't want the
plugin at all.

### Image-to-3D (runs on the host)

The same plugin also registers `generate_3d`: give it a photo of an object and
the host builds a textured GLB with **Microsoft TRELLIS.2-4B**
(`~/.local_ai/trellis-silicon/out/` by default, or any `output_path`). Roughly
3 minutes at the default `512` pipeline and 8+ minutes at `1024` /
`1024_cascade`, plus any queue wait. Nothing to install locally; re-run the
installer with `--update` (`-Update` on Windows) to pick the tool up. Weights
are MIT-licensed code plus the DINOv3 license; the host admin has accepted it.

### Resumable chat (opt-in, inside OpenCode)

A reply normally lives and dies with your connection: if your laptop sleeps or
the network blips, OpenCode retries the request and the host starts the reply
over. Turn on **resumable chat** and the host keeps writing the reply while you
are gone, and OpenCode picks it up when it reconnects. It is off by default and
is switched from inside OpenCode, not in the OpenCode config:

| In OpenCode | What it does |
|---|---|
| `/resumable on` / `off` / `status` | turn it on or off (off = exactly as before) |
| Esc | stops the reply on the host at once (OpenCode reports a user interrupt and the plugin sends an explicit cancel) |
| `/background` | "I am stepping away": the reply being written finishes on the host even if you are gone more than 2 minutes |

Without Esc or `/background`, a drop gets a 2-minute window to reconnect; if you
do not come back the host cancels the reply and frees the model for others.
Every reply is locked to your key the moment it finishes and deleted 15 minutes
after OpenCode has received it (2 hours if it never did); see the website's
*Privacy & security* tab. The commands confirm by printing a `[local-ai]` message in
the conversation; OpenCode shows it in an error-styled box, nothing is wrong.
The switch is the file `~/.local_ai/client-state.json`. Needs OpenCode 2.x with the
current plugin API (the installer's `--update` installs it).

### Memory, schedules and a home base (opt-in, on your own machines)

OpenCode can remember things about you: type `/memory on`. It saves what you ask it to,
and lasting facts it learns on its own, and tells you in one line each time it saves. The
client installer adds only this plugin, and it does nothing until you turn it on.

An always-on Mac or Windows PC of yours can also be a **home base** that keeps your memory,
chats and schedules for all your devices, and can notify your phone when a schedule or a reply finishes.
It has a separate installer, `local-ai-homebase-install.sh` (Mac) or `local-ai-homebase-install.ps1`
(Windows), that you run on that one computer only. None of this is stored on the shared host.
A home base on a Mac can also give the agent a web browser for bookings, which asks you before
anything that books or pays; you can watch it or take over from the chat page, even on a phone.
With a home base, the chat page also has **Everything**: one chat that knows all the others and
files each request into the one it belongs in, and your other AI agents can ask it over MCP
(claude.ai and Claude Desktop sign in to it; Claude Code, Codex and others use a key).
It can also show and drive the OpenCode sessions on the home base computer, from your phone.
How to:
[MEMORY_AND_SCHEDULES.md](MEMORY_AND_SCHEDULES.md).

## Prerequisites

1. **Tailscale access** — your machine must be in the host's tailnet. The
   installer installs Tailscale and logs you in, but you need tailnet
   credentials from the network owner.
2. **An API key** — request one on the chat page (https://luckysourdough.com/chat.html →
   *Request one*). Your browser makes the key (`mtr_...`) and shows it once; the host admin
   approves the request without ever seeing the key. (The admin can still make one with
   `./local-ai-router.sh key add <Your Name>`, but then they have seen it.)

---

## Install on macOS

Copy `local-ai-client-install.sh` to your machine (clone this repo, scp, AirDrop,
etc.), then:

```bash
cd /tmp   # or wherever you put it
chmod +x local-ai-client-install.sh
./local-ai-client-install.sh --base https://<host-tailnet-name>.ts.net
```

It asks for your key and does not show it as you paste: that keeps it out of your shell's
history and out of what other accounts on the computer can see (`ps`). `--key mtr_...` and
the `LOCAL_AI_KEY` environment variable still work. Windows: `-Key`, `LOCAL_AI_KEY`, or typed when
asked. The finished config and its backups (the newest five are kept) are readable by your
account only. If it cannot read your existing `opencode.jsonc`, it stops and changes nothing.
It exits 0 when everything is set up, 3 when it needs you to finish something first (log in to
Tailscale, open the Tailscale app) and run it again, and 4 when it installed but the final check
against the host failed.

**What it does** (in order):

1. Installs Tailscale (via Homebrew cask) and logs in if needed (skipped on a Mac where another
   account already uses Tailscale: there is one for the whole Mac, and the host answers without it)
2. Installs OpenCode (latest release)
3. Installs the `local-ai-session-headers` plugin (byte-identical to host
   version) and the `local-ai-image-generation` plugin (an HTTP client for the
   host's image and video job services — see Media generation above; also
   shipped in this repo under `plugins/`). Use `--skip-image` to skip the
   media plugin
4. Writes `~/.config/opencode/opencode.jsonc` with all 6 providers and both
   plugins
5. Logs you in to Tailscale if needed, then verifies connectivity to the
   router and the host's image and video services

**Options:**
- `--fresh` — write a clean Local AI-only config (preserves existing config as
  backup)
- Without `--fresh` — merges Local AI providers into any existing config,
  preserving other providers

Re-run anytime to re-verify or repair.

## Install on Windows

Copy `local-ai-client-install.ps1` to your machine (clone this repo, scp, USB,
etc.), then open PowerShell 5.1+ (or PowerShell 7) as a regular user:

```powershell
Copy-Item local-ai-client-install.ps1 C:\Users\<user>\Downloads\
cd C:\Users\<user>\Downloads
.\local-ai-client-install.ps1 -Base "https://<host-tailnet-name>.ts.net" -Key "mtr_XXXXXXX"
```

**What it does** (in order):

1. Installs Tailscale (via winget) and logs in if needed
2. Downloads and extracts OpenCode for Windows
3. Installs the `local-ai-session-headers` plugin (byte-identical to host
   version) and the `local-ai-image-generation` plugin — image and video
   generation run on the host, so Windows gets them too (`-SkipImage`
   skips the media tools)
4. Writes `%USERPROFILE%\.config\opencode\opencode.jsonc` with all 6
   providers and both plugins
5. Logs you in to Tailscale if needed, then verifies connectivity to the
   router and the host's image and video services

**Options:**
- `-Fresh` — write a clean Local AI-only config (preserves existing config as
  backup)
- Without `-Fresh` — merges Local AI providers into any existing config,
  preserving other providers

Re-run anytime to re-verify or repair.

### Updating after the host changes models

The installer **discovers model IDs from the host at install time** instead
of shipping hardcoded values. If the host adds, removes, or renames models,
just re-run the same command — the script overwrites the Local AI providers with
the discovered IDs and leaves any non-Local AI providers untouched.

If the model IDs haven't changed (most of the time), re-running is a no-op and
harmless. You **don't need to do anything** if you already ran the installer —
your config is already correct.

---

## Using OpenCode

After installation, open a new terminal and run:

```bash
opencode
```

- Starts on **Mistral 5 Nano** (the installer's default)
- Switch models with `/models`
- Subagents use the same model as the main agent (it is already loaded)
- Ask for an image (e.g. "draw me a…") or a short clip (e.g. "animate
  this") — the agent uses the ComfyUI tools / `generate_video`, which run on
  the host; they are not router models. Video jobs take hours, so confirm
  with the agent before firing one.
- The first request to a model that is not loaded waits ~11 s while it
  loads. Later requests are fast.

Your API key and the host URL live in `~/.config/opencode/opencode.jsonc`
(`%USERPROFILE%\.config\opencode\opencode.jsonc` on Windows).

## Configuration Reference

All providers share these settings:

- **context**: per model, set by the installer to match the host (Mistral 5 Nano and Qwen4 458752, Muse Glimmer 131072)
- **KV cache**: q8
- **output**: 32768 for Mistral 5 Nano (its thinking counts toward it), 16384 for the others
- **compaction**: `{ "auto": true, "buffer": "25%" }`

## Troubleshooting

### Windows: "is not digitally signed" / script will not run

Windows blocks scripts downloaded from the internet. Unblock this one file,
then run it as usual:

```powershell
Unblock-File .\local-ai-client-install.ps1
.\local-ai-client-install.ps1 -Update
```

Or bypass the policy for a single run, without changing any setting:
`powershell -ExecutionPolicy Bypass -File .\local-ai-client-install.ps1 -Update`.

### "Could not connect" / "NeedsLogin"

Open the Tailscale app and log in. The installer handles this automatically on
first run.

### 503 on model requests

The router may be processing a queued request or loading a model. Wait a
moment and retry.

### Key rejected (401)

If you replaced your key in the chat page (Settings → Key), run the installer again with the
new one. Otherwise the host admin may have revoked it: request a new key on the chat page.

Then re-run the client installer with the new key.

### Need help with the host side?

Router management, key creation, usage tracking, and Tailscale serve setup are
documented in the `local-ai-host` repo (`README.md`) — that's for the machine
running the models, not for you.
