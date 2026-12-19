#!/usr/bin/env bash
#
# mtplx-client-install.sh
#
# Version: 2026-12-14-2358
#
# One-shot installer for the MTPLX *client* side of the shared-models setup.
# Run this on each remote person's Mac or Linux computer (Windows: the .ps1). It does
# everything a remote user needs to use the MTPLX models through their own local OpenCode,
# over Tailscale:
#
#   1. Installs Tailscale            (brew install --cask tailscale; on Linux Tailscale's own
#                                     install script, which asks for your password)
#   2. Installs OpenCode             (official installer, binary in ~/.opencode/bin)
#   3. Installs two plugins: mtplx-session-headers (routing fixes) and
#      mtplx-image-generation (`generate_image`, `cancel_image`,
#      `upscale_image`, `review_image`, `generate_video` and
#      `generate_3d` tools
#      that call the host's media job services — nothing model-related is
#      installed on this machine)
#   4. Writes ~/.config/opencode/opencode.jsonc so the MTPLX providers your key can use
#      point at the host's Tailscale URL with your personal API key, and adds
#      the host's ComfyUI MCP server (mcp.servers.comfyui — S.'s agent-kit
#      tools, served by the host over streamable HTTP) and its Studio MCP server
#      (mcp.servers.studio — speech, sound, music, text in images, video, in MLX)
#   5. Logs Tailscale in (prints a URL you click exactly once)
#   6. Verifies the connection to the host
#
# It also installs the mtplx-memory plugin, off until you run /memory on in OpenCode:
# it remembers what you ask it to, in ~/.mtplx/memory on this computer. A home base (memory,
# chats and schedules shared by all your devices) is a separate setup on one always-on
# Mac or Linux computer: mtplx-homebase-install.sh. See MEMORY_AND_SCHEDULES.md in the
# client repo.
#
# For subsequent updates (plugin fixes, config tweaks) users can re-run with
# --update and no arguments — the script reads base + key from their existing
# opencode.jsonc:
#
#   ./mtplx-client-install.sh --update
#
# Only prompts and streamed completion tokens cross the wire — the session,
# files and tool output stay on this machine. That is what keeps it usable on a
# slow uplink.
#
# ---------------------------------------------------------------------------
# Usage
# ---------------------------------------------------------------------------
#   ./mtplx-client-install.sh --base https://<host-tailnet-name>.ts.net --key mtr_XXXX
#                             [--hostname alice-mac]
#
#   --base URL      the host's Tailscale origin, no trailing path.
#                   (The host runs `tailscale serve --bg http://127.0.0.1:8100`;
#                    `tailscale serve status` prints the exact https name.)
#   --key KEY       your personal MTPLX API key, generated on the host with
#                   `./mtplx-router.sh key add <name>`. Shown once there.
#   --hostname H    optional friendly Tailscale name for this machine
#                   (defaults to the computer's name).
#
# Optional:
#   --fresh         write a clean MTPLX-only config instead of merging into any
#                   existing opencode.jsonc. (An existing file is always backed
#                   up to opencode.jsonc.bak-<timestamp> first, so nothing is
#                   lost either way.)
#   --skip-tailscale   / --skip-opencode   re-run a single part without redownloading
#   --skip-image       do not install the media-generation plugin (image + video)
#   --no-verify         skip the network verification at the end
#   --update          re-read base + key from your existing config and re-apply
#                     plugins + config merge (no key needed), and bring
#                     OpenCode up to 2.x if it is older.  If the config
#                     file doesn't exist yet, falls through to normal setup.
#   -h | --help
#
# Every step is idempotent — re-running the script is safe and just repairs
# whatever is missing.
#
# ---------------------------------------------------------------------------
set -euo pipefail

# ---------------------------------------------------------------------------
# Pretty output
# ---------------------------------------------------------------------------
if [ -t 1 ]; then
  B=$'\033[1m'; D=$'\033[0;2m'; G=$'\033[0;32m'; R=$'\033[0;31m'; O=$'\033[0;33m'
  C=$'\033[0m'
else
  B=""; D=""; G=""; R=""; O=""; C=""
fi
say()  { printf '%s\n' "${B}${*}${C}"; }
ok()   { printf '%s\n' "${G}  ✓${C} ${*}"; }
info() { printf '%s\n' "${D}  · ${*}${C}"; }
warn() { printf '%s\n' "${O}  ! ${*}${C}"; }
err()  { printf '%s\n' "${R}  ✗ ${*}${C}" >&2; }
step() { printf '\n%s\n' "${B}== ${*} ==${C}"; }

# ---------------------------------------------------------------------------
# Version
# ---------------------------------------------------------------------------
INSTALLER_VERSION="2026-12-18-1610"

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
BASE="" KEY="" HOSTNAME="" FRESH=0 SKIP_TS=0 SKIP_OC=0 SKIP_IMG=0 NO_VERIFY=0 UPDATE=0
usage() { sed -n '2,42p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --base|--key|--hostname)
      # a flag without its value said nothing and stopped (shift 2 failed): review Q25
      [ $# -ge 2 ] && [ -n "$2" ] || { err "$1 needs a value"; usage; exit 2; }
      if [ "$1" = "--base" ]; then BASE="$2"; elif [ "$1" = "--key" ]; then KEY="$2"; else HOSTNAME="$2"; fi
      shift 2 ;;
    --fresh)         FRESH=1; shift ;;
    --skip-tailscale) SKIP_TS=1; shift ;;
    --skip-opencode)  SKIP_OC=1; shift ;;
    --skip-image)     SKIP_IMG=1; shift ;;
    --no-verify)     NO_VERIFY=1; shift ;;
    --update)        UPDATE=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *) err "unknown argument: $1"; usage; exit 2 ;;
  esac
done

# Tailscale hostname defaults to the computer's name.
if [ -z "$HOSTNAME" ]; then
  HOSTNAME="$(scutil --get ComputerName 2>/dev/null || hostname -s 2>/dev/null || echo mtplx-client)"
fi
# Normalise: tailscale wants a DNS-ish label.
# Letters, digits and dashes only: a name like "Kim's Mac" kept its apostrophe, which tailscale
# refuses (plausible list); as the Windows installer does.
HOSTNAME="$(printf '%s' "$HOSTNAME" | tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -e 's/[^a-z0-9-]/-/g' -e 's/--*/-/g' -e 's/^-//' -e 's/-$//' | cut -c1-63)"
[ -n "$HOSTNAME" ] || HOSTNAME="mtplx-client"

# ---------------------------------------------------------------------------
# --update mode: read base + key from existing config if not provided
# ---------------------------------------------------------------------------
if [ "$UPDATE" = "1" ] && { [ -z "$BASE" ] || [ -z "$KEY" ]; }; then
  CONFIG_DIR="$HOME/.config/opencode"
  CONFIG="$CONFIG_DIR/opencode.jsonc"
  if [ -f "$CONFIG" ]; then
    info "reading base + key from existing config ($CONFIG)…"
    # Extract the first provider's baseURL and apiKey from the merged config.
    # The Python helper below parses JSONC (comments + trailing commas).
    eval "$(python3 - "$CONFIG" <<'MTPLX_READ_CFG'
import json, sys, os, re

cfg_path = sys.argv[1]
with open(cfg_path) as f:
    text = f.read()

# Strip // and /* */ comments (string-aware) and trailing commas (string-aware).
def _no_comments(text):
    out, i, n = [], 0, len(text)
    in_str = esc = False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        out.append(c)
        i += 1
    return "".join(out)


def _no_trailing_commas(text):
    out, i, n = [], 0, len(text)
    in_str = esc = False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
            continue
        if c == ",":
            j = i + 1
            while j < n and text[j] in " \t\r\n":
                j += 1
            if j < n and text[j] in "}]":
                i += 1
                continue
        out.append(c)
        i += 1
    return "".join(out)


def strip_jsonc(text):
    """JSONC to JSON: comments first, then trailing commas, both string-aware, and a UTF-8 BOM
    dropped. Doing commas in the same pass kept a comma that a comment followed, so a valid
    config failed to parse and was rewritten from nothing (audit 2026-12-11, I2)."""
    return _no_trailing_commas(_no_comments(text.lstrip("\ufeff")))

try:
    cfg = json.loads(strip_jsonc(text))
except Exception:
    sys.exit(1)

providers = cfg.get("providers", {})
# the models that exist, then removed ones: an old config may hold only those
for pid in ["mtplx-inkling", "mtplx-qwen4", "mtplx-qwen4ou", "mtplx-qwen4ou8", "mtplx-qwen48", "mtplx-gemma4u", "mtplx-gemma4", "mtplx", "mtplx-27b", "mtplx-35b", "mtplx-flashnext", "mtplx-sushi", "mtplx-qwen4u", "mtplx-qwen35u"]:
    if pid in providers:
        settings = providers[pid].get("settings", {})
        base_url = settings.get("baseURL", "")
        api_key = settings.get("apiKey", "")
        if base_url and api_key:
            # baseURL is like https://host.ts.net/mtplx-qwen48/v1 — strip provider suffix
            # to get the base origin
            base_origin = re.sub(r'/mtplx(-\w+)?(/v1)?$', '', base_url)
            # shell-quoted for the eval below, so a value with quotes or a command substitution
            # in it stays text: review Q25. Keep quotes and parens out of this heredoc, which
            # bash 3.2 parses inside the command substitution.
            import shlex
            print("FOUND_BASE=" + shlex.quote(base_origin))
            print("FOUND_KEY=" + shlex.quote(api_key))
            break
MTPLX_READ_CFG
)"
    # only what was not given: --update --key NEW keeps NEW (it used to read the old key back
    # over it: audit 2026-12-11, I5)
    BASE="${BASE:-${FOUND_BASE:-}}"
    KEY="${KEY:-${FOUND_KEY:-}}"
    if [ -n "$BASE" ] && [ -n "$KEY" ]; then
      ok "found base=$BASE key=${KEY:0:8}… in existing config"
    else
      warn "existing config found but could not read base + key — falling through to normal setup"
    fi
  else
    warn "no existing config found ($CONFIG) — falling through to normal setup"
  fi
fi

# The key need not be on the command line (where `ps` shows it to other accounts and the shell
# keeps it in its history: audit 2026-12-11, I6): MTPLX_KEY, or asked for here, unechoed.
if [ -z "$KEY" ] && [ -n "${MTPLX_KEY:-}" ]; then KEY="$MTPLX_KEY"; fi
if [ -z "$KEY" ] && [ -n "$BASE" ] && { : < /dev/tty; } 2>/dev/null; then
  printf "Your MTPLX key (mtr_..., not shown as you type or paste): " > /dev/tty
  IFS= read -r -s KEY < /dev/tty || KEY=""
  printf "\n" > /dev/tty
fi
if [ -z "$BASE" ] || [ -z "$KEY" ]; then
  err "both --base and a key are required (--key, MTPLX_KEY, or typed when asked)."
  echo
  usage
  exit 2
fi
case "$KEY" in
  mtr_*) : ;;
  *) err "that is not an MTPLX key (it starts with mtr_)."; exit 2 ;;
esac
BASE="${BASE%/}"   # strip a trailing slash
case "$BASE" in
  http*) : ;;
  *) BASE="https://$BASE" ;;
esac

say "MTPLX client installer (v${INSTALLER_VERSION})"
if [ "$UPDATE" = "1" ]; then
  say ""
  say "${O}─── update mode ───${C}"
  say "Re-applying plugins and config merge using credentials already stored"
  say "in your opencode.jsonc.  Nothing is deleted; your other providers are"
  say "preserved."
  say ""
fi
info "host origin : $BASE"
info "tailscale   : $HOSTNAME"
info "api key     : ${KEY:0:8}… (omitted)"

# ---------------------------------------------------------------------------
# 0. Preflight
# ---------------------------------------------------------------------------
step "Preflight"
OS="$(uname -s)"
case "$OS" in
  Darwin) OSNAME=macOS ;;
  Linux)  OSNAME="$( . /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-Linux}" || echo Linux)" ;;
  *) err "this installer is for macOS or Linux. On Windows, use mtplx-client-install.ps1."; exit 1 ;;
esac
# A fresh Ubuntu desktop has no curl: install it with the system's package manager (asks for
# the password once). Other systems: the message below says what is missing.
if [ "$OS" = "Linux" ] && ! command -v curl >/dev/null 2>&1; then
  for pm in "apt-get install -y" "dnf install -y" "zypper --non-interactive install" "pacman -S --noconfirm"; do
    if command -v "${pm%% *}" >/dev/null 2>&1; then
      warn "curl is not installed; installing it: sudo ${pm} curl (you may be asked for your password)"
      sudo ${pm} curl >/dev/null || true
      break
    fi
  done
fi
for tool in curl python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    err "required tool '$tool' is not installed."
    exit 1
  fi
done
ok "$OSNAME + curl + python3 present"

# Homebrew (needed for the Tailscale cask).
need_brew() {
  if [ "$SKIP_TS" = "1" ] || [ "$OS" != "Darwin" ]; then return 0; fi
  if command -v brew >/dev/null 2>&1; then return 0; fi
  warn "Homebrew not found — installing it (this downloads the installer)."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  # Add brew to PATH for Apple Silicon / Intel in this session.
  if [ -x /opt/homebrew/bin/brew ]; then eval "$(/opt/homebrew/bin/brew shellenv)"; fi
  if [ -x /usr/local/bin/brew ]; then eval "$(/usr/local/bin/brew shellenv)"; fi
}
need_brew
if [ "$SKIP_TS" = "1" ]; then info "skipping Homebrew/Tailscale install (--skip-tailscale)"
elif [ "$OS" = "Darwin" ]; then ok "Homebrew present"; fi

# Make sure the OpenCode binary directory is on PATH for this session.
export PATH="$HOME/.opencode/bin:$PATH"

# ---------------------------------------------------------------------------
# Helper: ensure ~/.opencode/bin is on PATH via shell profile
# Writes to every common profile file so it works regardless of shell
# type (login vs interactive) or shell (zsh vs bash).
# ---------------------------------------------------------------------------
ensure_opencode_path() {
  local entry='export PATH="$HOME/.opencode/bin:$PATH"'
  local rcfiles=("$HOME/.zprofile" "$HOME/.zshrc" "$HOME/.bash_profile" "$HOME/.bashrc" "$HOME/.profile")
  # the login shell's own file is created if missing (zsh is the macOS default); others only if
  # they exist: a new ~/.bash_profile would stop bash reading ~/.profile (audit 2026-12-11, I12)
  local mine="$HOME/.zprofile"
  case "${SHELL:-}" in */bash) mine="$HOME/.bash_profile"; [ -f "$HOME/.profile" ] && [ ! -f "$mine" ] && mine="$HOME/.profile" ;; esac
  for rcfile in "${rcfiles[@]}"; do
    [ -z "$rcfile" ] && continue
    if [ ! -f "$rcfile" ] && [ "$rcfile" != "$mine" ]; then
      continue
    fi
    if [ -f "$rcfile" ] && grep -qF '$HOME/.opencode/bin' "$rcfile" 2>/dev/null; then
      continue  # already present in this file
    fi
    echo "" >> "$rcfile"
    echo "# MTPLX: OpenCode binary path" >> "$rcfile"
    echo "$entry" >> "$rcfile"
    ok "Added OpenCode to PATH in $rcfile"
  done
}

# ---------------------------------------------------------------------------
# 1. Tailscale
# ---------------------------------------------------------------------------
if [ "$SKIP_TS" = "1" ]; then
  step "Tailscale (skipped)"
  info "--skip-tailscale set."
else
  step "1/5  Install Tailscale"
  if [ "$OS" = "Linux" ]; then
    if command -v tailscale >/dev/null 2>&1; then
      ok "Tailscale already installed."
    else
      info "curl -fsSL https://tailscale.com/install.sh | sh  (Tailscale's own installer; it asks for your password)"
      curl -fsSL https://tailscale.com/install.sh | sh || { err "Tailscale's installer failed. Install it from https://tailscale.com/download/linux, or re-run with --skip-tailscale."; exit 1; }
      ok "Tailscale installed."
    fi
    # its daemon is a system service (the install script starts it; this covers one that is off)
    if ! systemctl is-active --quiet tailscaled 2>/dev/null; then
      info "starting the Tailscale service: sudo systemctl enable --now tailscaled"
      sudo systemctl enable --now tailscaled >/dev/null 2>&1 || true
    fi
  elif [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ] || brew list --cask tailscale >/dev/null 2>&1; then
    # an App Store or standalone Tailscale counts: brew would refuse to install over it (audit I7)
    ok "Tailscale already installed."
  else
    info "brew install --cask tailscale  (you may be asked for your password)"
    brew install --cask tailscale
    ok "Tailscale installed."
  fi

  # The cask installs the menu-bar app; launching it starts the local daemon
  # that the `tailscale` CLI talks to.
  if [ "$OS" = "Darwin" ]; then
    info "launching the Tailscale app so its daemon starts…"
    open -a Tailscale >/dev/null 2>&1 || true
  fi

  ts_status() { tailscale status 2>&1 || true; }
  daemon_ready() {
    local out
    out="$(ts_status)"
    # "ready" = the CLI reached a daemon (it says Logged out / in / a node),
    # as opposed to "could not connect to tailscaled".
    if printf '%s' "$out" | grep -qiE 'could not connect|no such file|connection refused|tailscaled is not running'; then
      return 1
    fi
    return 0
  }
  if daemon_ready; then
    ok "Tailscale daemon is running."
  else
    warn "Waiting for the Tailscale daemon to come up (up to ~90s)…"
    for _ in $(seq 1 30); do
      daemon_ready && { ok "Tailscale daemon is running."; break; }
      sleep 3
    done
    if ! daemon_ready && [ "$OS" = "Linux" ]; then
      err "the Tailscale service is not running. Start it (sudo systemctl enable --now tailscaled) and re-run."
      exit 3
    elif ! daemon_ready; then
      warn "Still not connected. Open the Tailscale menu-bar app, make sure it"
      warn "appears in the top-right of the menu bar, then press Enter to continue."
      read -r -s _ || true
      daemon_ready || { err "Tailscale daemon is not reachable. Fix the app and re-run."; exit 1; }
      ok "Tailscale daemon is running."
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 2. OpenCode
# ---------------------------------------------------------------------------
# Only OpenCode 2.x reads the config this installer writes. 1.x installs (and
# `opencode upgrade` without --major, which stays on 1.x) show no MTPLX models.
oc_major() {
  opencode --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1 | cut -d. -f1
}

ensure_current_opencode() {
  local major
  major="$(oc_major)"
  if [ -z "$major" ] || [ "$major" -ge 2 ] 2>/dev/null; then return 0; fi
  warn "OpenCode $(opencode --version 2>/dev/null | head -1) is too old (2.x needed); upgrading."
  info "opencode upgrade --major"
  opencode upgrade --major || warn "'opencode upgrade --major' failed."
  hash -r 2>/dev/null || true
  major="$(oc_major)"
  if [ -n "$major" ] && [ "$major" -lt 2 ]; then
    info "still $(opencode --version 2>/dev/null | head -1); running the official installer: curl -fsSL https://opencode.ai/v2/install | bash"
    curl -fsSL https://opencode.ai/v2/install | bash || warn "official installer failed."
    # Make the new copy win over an older one earlier on PATH, for this session.
    [ -x "$HOME/.opencode/bin/opencode" ] && export PATH="$HOME/.opencode/bin:$PATH"
    hash -r 2>/dev/null || true
    major="$(oc_major)"
  fi
  if [ -n "$major" ] && [ "$major" -ge 2 ]; then
    ok "OpenCode is now $(opencode --version 2>/dev/null | head -1)"
  else
    warn "OpenCode is still $(opencode --version 2>/dev/null | head -1). Install 2.x from https://opencode.ai/v2/docs and re-run this script."
  fi
}

if [ "$SKIP_OC" = "1" ]; then
  step "OpenCode (skipped)"
  info "--skip-opencode set."
else
  step "2/5  Install OpenCode"
  if command -v opencode >/dev/null 2>&1; then
    ok "OpenCode already installed: $(opencode --version 2>/dev/null | head -1 || true)"
    ensure_opencode_path
    ensure_current_opencode
  else
    info "curl -fsSL https://opencode.ai/v2/install | bash"
    if curl -fsSL https://opencode.ai/v2/install | bash; then
      ok "OpenCode installed to ~/.opencode/bin."
    else
      warn "official installer failed; falling back to npm (needs Node.js)."
      command -v npm >/dev/null 2>&1 || { err "npm not found; install Node.js or re-run."; exit 1; }
      npm install -g @opencode/cli
      ok "OpenCode installed via npm."
    fi
    hash -r 2>/dev/null || true
    if ! command -v opencode >/dev/null 2>&1; then
      # The installer writes PATH into the shell rc, but not this session.
      if [ -x "$HOME/.opencode/bin/opencode" ]; then
        export PATH="$HOME/.opencode/bin:$PATH"
        ok "OpenCode found at ~/.opencode/bin (open a new terminal later for PATH)."
      else
        err "OpenCode installed but not found on PATH."
        exit 1
      fi
    fi
    ensure_opencode_path
  fi
fi

# ---------------------------------------------------------------------------
# 3. MTPLX plugins: session headers (routing fixes) + image generation
# ---------------------------------------------------------------------------
step "3/5  Install MTPLX plugins"
PLUGIN_DIR="$HOME/.config/opencode/plugins/mtplx-session-headers"
IMAGE_PLUGIN_DIR="$HOME/.config/opencode/plugins/mtplx-image-generation"
mkdir -p "$PLUGIN_DIR"
# the plugins get the key: written private from the start, not only chmod-ed at the end
# (audit 2026-12-11, I4; a run that stopped early left them readable by other accounts)
MTPLX_OLD_UMASK="$(umask)"
umask 077

# Fill in __MTPLX_BASE__ and __MTPLX_KEY__: the key goes in through the environment, never on a
# command line (sed's arguments are visible to other accounts in `ps`: audit I6).
fill_placeholders() {
  MTPLX_FILL_BASE="$BASE" MTPLX_FILL_KEY="$KEY" python3 - "$1" <<'MTPLX_FILL'
import os, sys
p = sys.argv[1]
with open(p, encoding="utf-8") as f:
    t = f.read()
t = t.replace("__MTPLX_BASE__", os.environ["MTPLX_FILL_BASE"]).replace("__MTPLX_KEY__", os.environ["MTPLX_FILL_KEY"])
with open(p, "w", encoding="utf-8") as f:
    f.write(t)
MTPLX_FILL
}

cat > "$PLUGIN_DIR/index.js" <<'MTPLX_PLUGIN_INDEX'
const mtplxProviderID = (input) =>
  input?.model?.providerID || input?.provider?.id;
const mtplxProviderIDs = new Set(["mtplx-inkling", "mtplx-qwen4ou8", "mtplx-qwen48", "mtplx-gemma4u", "mtplx-gemma4"]);

const mtplxInjectedOutputCap = 32000;
const mtplxRequestedOutputHeader = "x-mtplx-max-response-tokens";
const mtplxInjectedQwenTemperature = 0.55;
const mtplxInjectedQwenTopP = 1;

export const MTPLXSessionHeaders = async () => ({
  "chat.headers": async (input, output) => {
    output.headers ||= {};
    const providerID = mtplxProviderID(input);
    if (providerID && !mtplxProviderIDs.has(providerID)) return;
    output.headers["x-mtplx-client"] = "opencode";
    if (input?.sessionID) {
      output.headers["x-mtplx-session-id"] = String(input.sessionID);
    }
    if (input?.message?.id) {
      output.headers["x-mtplx-client-turn-id"] = String(input.message.id);
    }
  },
  "chat.params": async (input, output) => {
    const providerID = mtplxProviderID(input);
    if (providerID && !mtplxProviderIDs.has(providerID)) return;
    // OpenCode sends maxOutputTokens = min(limit.output, 32000) with every
    // request and hands this hook the model with its limit and headers.
    // MTPLX writes limit.output as OpenCode's reply reserve, half the window
    // and at most 32,000 (#480), so by default that value is OpenCode's own
    // and is stripped: the server's own limits apply. An answer cap the user
    // asked MTPLX for (--max-response-tokens) is the model's
    // x-mtplx-max-response-tokens header and is sent whole, past OpenCode's
    // 32,000 ceiling; a limit.output that is not MTPLX's reserve is sent the
    // same way. Any other value is a cap set in OpenCode itself and passes
    // through untouched.
    const positive = (value) => (Number.isInteger(value) && value > 0 ? value : null);
    const limit = input?.model?.limit;
    const configuredOutput = positive(limit?.output);
    const opencodeDefault = configuredOutput === null
      ? mtplxInjectedOutputCap
      : Math.min(configuredOutput, mtplxInjectedOutputCap);
    if (output.maxOutputTokens === opencodeDefault) {
      const context = positive(limit?.context);
      const mtplxReserve = context === null
        ? null
        : Math.min(mtplxInjectedOutputCap, Math.max(1, Math.floor(context / 2)));
      const requested = positive(Number(input?.model?.headers?.[mtplxRequestedOutputHeader]));
      output.maxOutputTokens = requested
        ?? (configuredOutput !== null && configuredOutput !== mtplxReserve
          ? configuredOutput
          : undefined);
    }
    // OpenCode <= 1.18.20 (Desktop 1.18.18 included) injects a qwen-keyed
    // sampler (temperature 0.55, topP 1) for any model id containing
    // "qwen"; 1.18.21 removed the rule. Strip exactly that injected pair so
    // the MTPLX server's family-native sampler applies; any other value is
    // a deliberate client choice and passes through untouched.
    const modelID = String(input?.model?.id ?? input?.model?.modelID ?? "").toLowerCase();
    if (modelID.includes("qwen")) {
      if (output.temperature === mtplxInjectedQwenTemperature) {
        output.temperature = undefined;
      }
      if (output.topP === mtplxInjectedQwenTopP) {
        output.topP = undefined;
      }
    }
  }
});
export default MTPLXSessionHeaders;
MTPLX_PLUGIN_INDEX

cat > "$PLUGIN_DIR/server.js" <<'MTPLX_PLUGIN_SERVER'
// Older V1 imports index.js; modern V1 and V2 resolve this entrypoint.
// No prompt, tool-schema or generation-option rewriting belongs here.
import { MTPLXSessionHeaders } from "./index.js";
import { setupResumable } from "./resumable.js";
const providerIDs = ["mtplx-inkling", "mtplx-qwen4ou8", "mtplx-qwen48", "mtplx-gemma4u", "mtplx-gemma4"];
export default {
  id: "mtplx.session-headers",
  server: MTPLXSessionHeaders,
  async setup(ctx) {
    const handler = (event) => {
      event.headers["x-mtplx-client"] = "opencode";
      event.headers["x-mtplx-session-id"] = String(event.sessionID);
      if (event.kind) event.headers["x-mtplx-request-kind"] = String(event.kind);
    };
    for (const providerID of providerIDs) {
      await ctx.session.hook("model.request", handler, { providerID });
    }
    // Opt-in resumable chat (/resumable, /background, Esc); see resumable.js.
    // A failure here must never take the routing headers down with it.
    try {
      await setupResumable(ctx, providerIDs);
    } catch {}
  }
};
MTPLX_PLUGIN_SERVER

# Opt-in resumable chat (/resumable, /background, Esc-to-cancel). BASE/KEY are
# filled in below, exactly like the media plugin.
cat > "$PLUGIN_DIR/resumable.js" <<'MTPLX_PLUGIN_RESUMABLE'
// MTPLX resumable chat (opt-in), part of the mtplx-session-headers plugin.
//
// Off by default. `/resumable on` makes the host run each chat reply as a
// "resumable job": if your connection drops (laptop asleep, network blip) the
// reply keeps being written on the host and OpenCode reattaches to it when it
// retries, instead of starting the reply over. Nothing about OpenCode's config
// changes: the switch is a small state file, ~/.mtplx/client-state.json.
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
// While on, each primary model request carries `x-mtplx-resume: auto`; the host
// derives the retry key from the session id header and the request body, so a
// retry of the same request reattaches and the next step of the turn does not.
// A host that does not know the header ignores it.
//
// OpenCode 2.4 gives server plugins no quiet way to talk to the user, but the
// message of an error thrown by a command is shown in the conversation, so the
// commands confirm that way (it looks like an error banner; nothing is wrong).
//
// The MTPLX installer replaces __MTPLX_BASE__ and __MTPLX_KEY__ when it writes
// this file. Left in place, the commands say so and the header is not sent.
import { mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const BASE = "__MTPLX_BASE__"; // e.g. https://host.tailnet.ts.net
const KEY = "__MTPLX_KEY__";   // your mtr_... API key
const STATE_FILE = path.join(os.homedir(), ".mtplx", "client-state.json");

const configured = () => !BASE.includes("__MTPLX_") && !KEY.includes("__MTPLX_");

function readState() {
  try {
    return JSON.parse(readFileSync(STATE_FILE, "utf8")) || {};
  } catch {
    return {};
  }
}

function writeResumable(on) {
  mkdirSync(path.dirname(STATE_FILE), { recursive: true });
  // temp + rename: another reader (the memory plugin, mtplx-assist) never sees it half written (H12).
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
  throw new Error("[mtplx] " + text);
};

export async function setupResumable(ctx, providerIDs) {
  // 1. Ask the host for a resumable job on every primary chat request.
  const header = (event) => {
    if (event.kind === "primary" && configured() && isOn()) {
      event.headers["x-mtplx-resume"] = "auto";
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
          say("resumable chat is not set up: run the MTPLX client installer again (it fills in this host's address and your key).");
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
        if (!configured()) say("not set up: run the MTPLX client installer again.");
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
MTPLX_PLUGIN_RESUMABLE
fill_placeholders "$PLUGIN_DIR/resumable.js"
if grep -qE '__MTPLX_(BASE|KEY)__' "$PLUGIN_DIR/resumable.js"; then
  warn "could not fill in the resumable-chat plugin placeholders; /resumable will say it is not set up."
fi

cat > "$PLUGIN_DIR/package.json" <<'MTPLX_PLUGIN_PKG'
{
  "name": "mtplx-session-headers",
  "private": true,
  "type": "module",
  "main": "./index.js",
  "exports": {
    ".": "./index.js",
    "./server": "./server.js"
  }
}
MTPLX_PLUGIN_PKG

ok "plugin written to $PLUGIN_DIR"

if [ "$SKIP_IMG" = "0" ]; then
  # The media tools talk to the host's job services over the tailnet, so
  # they work on any machine - no local model, no Apple Silicon needed.
  # Video jobs run for hours on the host; the plugin polls until the clip
  # is done.
  mkdir -p "$IMAGE_PLUGIN_DIR"

  cat > "$IMAGE_PLUGIN_DIR/index.js" <<'MTPLX_IMG_INDEX'
// MTPLX media generation via MiniMax H3-Image / Qwen Image 2.1 / H3-Video,
// run on the host.
//
// Registers three agent-callable tools, `generate_image`, `generate_video`
// and `generate_3d` (Microsoft TRELLIS.2-4B, photo -> textured GLB), that call
// the host's job services over the tailnet:
//
//   POST <base>/image|video|3d/v1/jobs       -> submit, job id + queue pos
//   GET  <base>/image|video|3d/v1/jobs/<id>  -> poll status (position too)
//   GET  <base>/image/v1/jobs/<id>/image     -> finished PNG
//   GET  <base>/video/v1/jobs/<id>/video     -> finished MP4
//   GET  <base>/3d/v1/jobs/<id>/model        -> finished GLB
//
// The host serialises jobs behind one MLX lock, so any number of clients can
// fire at once; each one sees its queue position here through
// context.progress; files land where the user asks (defaults
// ~/.mtplx/h3-image-mlx/out and ~/.mtplx/h3-video-mlx/out on this machine).
// No local model, no Apple Silicon needed — this works the same on Windows.
//
// H3-Video jobs are long: one 5-second clip takes roughly 2.2-2.5 hours on
// the host and only 5-second clips are offered, so longer requests would
// exceed the host's 6-hour per-job timeout. Do not fire video jobs
// casually; confirm with the user before submitting one.
//
// The MTPLX installer replaces __MTPLX_BASE__ (host URL, e.g.
// https://<host>.<tailnet>.ts.net) and __MTPLX_KEY__ (your mtr_ key) when
// it writes this file. With placeholders left in place the tools still
// register, but return a clear "not installed" message.
import { existsSync } from "node:fs";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";

import { Plugin } from "@opencode/plugin";

const BASE = "__MTPLX_BASE__"; // e.g. https://host.tailnet.ts.net
const KEY = "__MTPLX_KEY__";   // your mtr_... API key
const IMG_API = `${BASE}/image`;
const VID_API = `${BASE}/video`;
const T3D_API = `${BASE}/3d`;

const IMG_OUT_DIR = path.join(os.homedir(), ".mtplx", "h3-image-mlx", "out");
const VID_OUT_DIR = path.join(os.homedir(), ".mtplx", "h3-video-mlx", "out");

const T3D_OUT_DIR = path.join(os.homedir(), ".mtplx", "trellis-silicon", "out");

const T3D_POLL_MS = 10000;
const T3D_TIMEOUT_MS = 2 * 60 * 60 * 1000; // queue + generation combined
const IMG_POLL_MS = 5000;
const IMG_TIMEOUT_MS = 60 * 60 * 1000; // queue + generation combined
const VID_POLL_MS = 60000;              // video jobs run for hours
const VID_TIMEOUT_MS = 7 * 60 * 60 * 1000; // outlasts the host's 6h job cap

const installed = !BASE.startsWith("__") && !KEY.startsWith("__");

const round32 = (value, fallback) => {
  const raw = Number.isInteger(value) ? value : fallback;
  const clamped = Math.min(4096, Math.max(256, raw));
  return Math.round(clamped / 32) * 32;
};

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// fetch with a JSON response; throws with the server's error message.
const request = async (url, init) => {
  const res = await fetch(url, init);
  if (!res.ok) {
    let detail = "";
    try {
      detail = (await res.json())?.error?.message || "";
    } catch {
      /* non-JSON error body */
    }
    throw new Error(`HTTP ${res.status}${detail ? `: ${detail}` : ""}`);
  }
  return res;
};

const jobStatus = async (api, jobId, signal) =>
  (
    await request(`${api}/v1/jobs/${jobId}`, {
      headers: { Authorization: `Bearer ${KEY}` },
      signal,
    })
  ).json();

// A blip (a dropped connection, the router restarting: no answer, or a 5xx/429) is retried with
// backoff until `deadline`; a refusal (another 4xx) is not. Before 2026-12-13 one blip during a
// long wait ended the tool call, and the clip that finished on the host was never saved (review Q3).
const isBlip = (e, signal) => {
  if (signal?.aborted) return false;
  const m = /^HTTP (\d+)/.exec(String(e?.message || ""));
  return !m || Number(m[1]) >= 500 || Number(m[1]) === 429;
};

const pollStatus = async (api, jobId, context, deadline) => {
  for (let wait = 2000; ; wait = Math.min(wait * 2, 60000)) {
    try {
      return await jobStatus(api, jobId, context.signal);
    } catch (e) {
      if (!isBlip(e, context.signal) || Date.now() + wait > deadline) throw e;
      try {
        await context.progress({ status: "Lost touch with the host; trying again…" });
      } catch {
        /* progress is best effort */
      }
      await sleep(wait);
    }
  }
};

// A finished job's file, with a few tries through blips.
const fetchResult = async (url, signal) => {
  for (let i = 0, wait = 2000; ; i++, wait *= 2) {
    try {
      const res = await request(url, { headers: { Authorization: `Bearer ${KEY}` }, signal });
      return Buffer.from(await res.arrayBuffer());
    } catch (e) {
      if (!isBlip(e, signal) || i >= 5) throw e;
      await sleep(wait);
    }
  }
};

const lostTouch = (api, jobId, e) =>
  `Lost touch with the MTPLX host while waiting for job ${jobId} ` +
  `(${String(e?.message || e).slice(0, 200)}). The job keeps going there: check it ` +
  `later with GET ${api}/v1/jobs/${jobId}.`;

// Ask the host to stop a queued or running job; returns the updated job.
const cancelJob = async (api, jobId, signal) =>
  request(`${api}/v1/jobs/${jobId}/cancel`, {
    method: "POST",
    headers: { Authorization: `Bearer ${KEY}` },
    signal,
  }).then((r) => r.json());

// Opt-in prompt enhancer (Phase "optional" of the host plan): a short
// rewrite through the ROUTER with the user's own key (so memory scheduling
// and usage logging keep working), tagged with x-mtplx-purpose so the stats
// page keeps it out of human request counts. It prefers the model the
// conversation itself is on — already loaded, so no eviction and the fastest
// answer — and falls back to Qwen4 35B-A3B (unrestricted: every key may use it;
// the 9B it used before is retired). Any failure, refusal, runaway thinking
// or slowness (cold model) falls back silently to the original prompt.
const ENHANCE_TIMEOUT_MS = 25000;
const ENHANCE_SYSTEM =
  "You prepare prompts for a text-to-image model. Rewrite the request " +
  "below as ONE richly detailed English prompt (2-3 sentences): subject, " +
  "art style, lighting, composition, mood. Keep every part of the user's " +
  "intent, keep any text to render verbatim in quotes, invent nothing " +
  "new. Reply with the rewritten prompt only.";
const ENHANCE_SYSTEM_EDIT =
  "You prepare instructions for an image-editing model that receives the " +
  "request together with one or more reference images. Rewrite the request " +
  "below as ONE precise English instruction (1-2 sentences) saying exactly " +
  "what to change and what must stay untouched. Keep any text to render " +
  "verbatim in quotes. Reply with the rewritten instruction only.";

// The router's model table (ids get renamed between releases) is fetched
// once and cached; entries carry the provider prefix the request needs.
let routerModels = null;
const routerModelTable = async (signal) => {
  if (routerModels) return routerModels;
  try {
    const res = await fetch(`${BASE}/router/models`, { signal });
    routerModels = (await res.json()).providers || [];
  } catch {
    /* stays null: retried next call; fallthrough paths below still work */
  }
  return routerModels;
};

// If a whole enhance attempt fails (cold host, runaway thinking, offline),
// back off for ten minutes instead of burning ENHANCE_TIMEOUT_MS per call.
// (No timers available in this runtime; the check runs at call time.)
let enhanceDisabledUntil = 0;

const enhancePrompt = async (prompt, signal, edit = false, sessionModel = "") => {
  if (Date.now() < enhanceDisabledUntil) return "";
  try {
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), ENHANCE_TIMEOUT_MS);
    const both = AbortSignal.any
      ? AbortSignal.any([signal, ctl.signal].filter(Boolean))
      : signal || ctl.signal;
    try {
      const table = (await routerModelTable(both)) || [];
      // Prefer the conversation's own model when it lives on this router
      // (resident, no memory shuffle), then Qwen4 35B-A3B 8-bit (unrestricted, so it
      // works for every key; the default since 2026-12-14). Anything else on this
      // machine is not asked.
      const wanted = table.find((p) => p.id === sessionModel) ||
        table.find((p) => p.prefix === "mtplx-qwen48") ||
        { prefix: "mtplx-qwen48", id: "mtplx-qwen4-35b-a3b-8bit" };
      const res = await fetch(`${BASE}/${wanted.prefix}/v1/chat/completions`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${KEY}`,
          "Content-Type": "application/json",
          "x-mtplx-purpose": "enhance_prompt",
        },
        body: JSON.stringify({
          model: wanted.id,
          messages: [
            {
              role: "user",
              content: `${edit ? ENHANCE_SYSTEM_EDIT : ENHANCE_SYSTEM}\n\n${prompt}`,
            },
          ],
          // Generous: some router models emit thinking first and the answer
          // after it. Well-behaved models stop early at no extra cost; a
          // runaway thinker just hits the cap and we fall back.
          max_tokens: 1500,
          temperature: 0.3,
          stream: false,
        }),
        signal: both,
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const text = String(
        (await res.json())?.choices?.[0]?.message?.content || "",
      ).trim();
      // A refusal or an echoed instruction is worse than the original.
      if (text.length > 8 && text.length < 2000) return text;
      // Empty content (e.g. all budget spent thinking) will repeat: back off.
      throw new Error("empty rewrite");
    } catch (err) {
      // The user cancelling the tool call is not the host's fault.
      if (!signal?.aborted) enhanceDisabledUntil = Date.now() + 10 * 60 * 1000;
      return "";
    } finally {
      clearTimeout(timer);
    }
  } catch {
    return "";
  }
};

// Read a local image and inline it as base64 for the host service;
// returns { name, data_base64 }.
const inlineImage = async (filePath) => {
  const buf = await readFile(filePath);
  if (buf.length > 16 * 1024 * 1024) {
    throw new Error(`${filePath} is over the 16 MB per-image limit.`);
  }
  return { name: path.basename(filePath), data_base64: buf.toString("base64") };
};

// Where the finished file should be stored: `wantPath` is the user's
// output_path option ("" = default dir). Paths without a matching
// extension are treated as directories and get a generated file name.
const resolveOutput = (wantPath, defaultDir, prefix, ext) => {
  const want = wantPath
    ? path.resolve(os.homedir(), wantPath.replace(/^~/, os.homedir()))
    : "";
  const stamp = new Date().toISOString().replace(/[-:T]/g, "").slice(0, 14);
  const generated = `${prefix}-${stamp}-${Math.random().toString(36).slice(2, 6)}.${ext}`;
  if (!want) return path.join(defaultDir, generated);
  const asDir =
    want.endsWith("/") ||
    want.endsWith(path.sep) ||
    !want.toLowerCase().endsWith(`.${ext}`);
  return asDir ? path.join(want, generated) : want;
};

// ComfyUI kit results live on the host, sealed to your key. These two tools
// move files between this machine and the host's /comfy routes.
const COMFY_API = `${BASE}/comfy`;
const COMFY_OUT_DIR = path.join(os.homedir(), ".mtplx", "comfy-out");
const COMFY_HANDLE = /^(job|upload):([A-Za-z0-9-]{4,40})\/([^/\\]{1,200})$/;
// Studio (the host's MLX media tools at /studio/mcp: speech, sound, music, text in images, video).
// Its files work like the ComfyUI kit's: handles in, sealed results out (host STUDIO.md).
const STUDIO_API = `${BASE}/studio`;
const STUDIO_OUT_DIR = path.join(os.homedir(), ".mtplx", "studio-out");
const STUDIO_HANDLE = /^job:(?:st_)?([a-f0-9]{16})\/([A-Za-z0-9._-]{1,120})$/;
const safeName = (name) =>
  path.basename(String(name)).replace(/[^A-Za-z0-9._-]+/g, "_").slice(0, 120) || "file";
const comfyFetch = async (url, init = {}) =>
  request(url, {
    ...init,
    headers: { Authorization: `Bearer ${KEY}`, ...(init.headers || {}) },
  });

export default Plugin.define({
  id: "mtplx.image-generation",
  async setup(ctx) {
    await ctx.tool.transform((editor) => {
      editor.add({
        name: "generate_image",
        description:
          "Generate or edit an image on the MTPLX host over the tailnet: " +
          "MiniMax H3-Image (default, best quality and text rendering) or " +
          "Qwen Image 2.1 turbo (model: \"qwen\" — quick drafts, variations " +
          "and edits, but low seed-to-seed variety). Text-to-image, or image " +
          "editing when reference images are given. Takes roughly 30-120s " +
          "per 1024x1024 image (longer if the queue is busy) and returns the " +
          "path of the saved PNG with its seed and size. To refine an image: " +
          "generate, look at the file if your model accepts image input, " +
          "then call again with references=[that file] and a prompt " +
          "describing only the change. Every call writes a new file — keep " +
          "each version, never overwrite the source image. Pass a result's " +
          "seed back in to reproduce that image exactly, or change one " +
          "parameter at a time to compare versions.",
        input: {
          type: "object",
          properties: {
            prompt: {
              type: "string",
              description:
                "Describe the image to generate, or the edit to apply when references are given. " +
                "Be concrete: subject, style, lighting, composition.",
            },
            model: {
              type: "string",
              enum: ["h3", "qwen"],
              description:
                "Generation model. Omit for h3 (MiniMax H3-Image): best " +
                "quality, best at rendering text. Use qwen (Qwen Image 2.1 " +
                "turbo) for fast drafts, many variations, or quick edits; " +
                "renders in seconds but keeps compositions similar across " +
                "seeds.",
            },
            width: {
              type: "integer",
              description: "Output width in pixels, multiple of 32, 256-4096. Default 1024.",
            },
            height: {
              type: "integer",
              description: "Output height in pixels, multiple of 32, 256-4096. Default 1024.",
            },
            seed: {
              type: "integer",
              description:
                "Optional seed for reproducible output. The host picks a " +
                "random one when omitted and reports it in the result, so " +
                "any image can be reproduced later.",
            },
            references: {
              type: "array",
              items: { type: "string" },
              description:
                "Absolute paths to up to 16 reference images to edit. Provide when the task is to " +
                "edit or remix existing pictures rather than a fresh generation.",
            },
            style: {
              type: "string",
              description:
                "Curated host style (implies model qwen). Read the live list " +
                "with its use-when notes from GET /v1/capabilities -> styles " +
                "and pick from the user's wording; omit to keep the model's " +
                "own look. Current catalog: consistency — pixel-stable edits " +
                "with reference_mode edit (keeps the picture aligned).",
            },
            style_strength: {
              type: "number",
              description: "Style strength 0-2; default is the style's own.",
            },
            negative_prompt: {
              type: "string",
              description: "qwen only: what to avoid, e.g. 'blurry, extra fingers'.",
            },
            steps: {
              type: "integer",
              description: "qwen only: sampler steps 1-64 (turbo default 8).",
            },
            memory_mode: {
              type: "string",
              enum: ["resident", "prefetch", "micro-fast", "micro"],
              description:
                "qwen only: host memory policy; default prefetch — leave it unless asked.",
            },
            reference_mode: {
              type: "string",
              enum: ["edit", "variation"],
              description:
                "qwen only, with references: edit = change what the prompt " +
                "says (default); variation = re-imagine the image, amount " +
                "set by strength.",
            },
            strength: {
              type: "number",
              description:
                "qwen only, reference_mode variation: 0-1 how much to change.",
            },
            transparent: {
              type: "boolean",
              description: "qwen only: ask for an RGBA (transparent) PNG.",
            },
            enhance_prompt: {
              type: "boolean",
              description:
                "Off by default. Let a host chat model rewrite the prompt into " +
                "a richer one before rendering — good for short or vague " +
                "requests; quoted text is kept verbatim. Uses the model your " +
                "conversation is on (instant when warm); falls back silently " +
                "to the original prompt when it is cold, busy or refused.",
            },
            output_path: {
              type: "string",
              description:
                "Optional path to store the PNG. Absolute, or relative to the home " +
                "directory; ~ is expanded. If it names a directory (or has no .png " +
                "extension), the file gets a generated name inside it; if it ends in " +
                ".png it is used as the file name. Default: ~/.mtplx/h3-image-mlx/out/.",
            },
          },
          required: ["prompt"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return {
              content:
                "Image generation is not configured: this plugin still holds the " +
                "__MTPLX_BASE__/__MTPLX_KEY__ placeholders. Run the MTPLX client " +
                "installer, or edit ~/.config/opencode/plugins/mtplx-image-generation/index.js " +
                "and replace them with your host URL and mtr_ key.",
            };
          }
          const refs = Array.isArray(input.references)
            ? input.references.filter((r) => typeof r === "string").slice(0, 16)
            : [];
          const missing = refs.filter((r) => !existsSync(r));
          if (missing.length) {
            return { content: `Reference image(s) not found: ${missing.join(", ")}` };
          }

          // Read reference images and inline them as base64 for the host.
          let references = [];
          try {
            for (const refPath of refs) {
              references.push(await inlineImage(refPath));
            }
          } catch (e) {
            return { content: String(e.message || e) };
          }

          const deadline = Date.now() + IMG_TIMEOUT_MS;
          const body = {
            prompt: String(input.prompt),
            width: round32(input.width, 1024),
            height: round32(input.height, 1024),
          };
          if (input.model === "qwen" || input.model === "h3") {
            body.model = input.model;
          }
          const modelLabel =
            body.model === "qwen" ? "Qwen Image 2.1 turbo" : "H3-Image";
          if (Number.isInteger(input.seed)) body.seed = input.seed;
          const style = typeof input.style === "string" ? input.style.trim() : "";
          if (style) body.style = style;
          if (style && Number.isFinite(input.style_strength)) {
            body.style_strength = Number(input.style_strength);
          }
          // Qwen-only generation options; the host 400s them on h3 jobs.
          const qwenOnly = {
            negative_prompt: (v) => typeof v === "string" && v.trim(),
            steps: (v) => Number.isInteger(v) && v >= 1 && v <= 64,
            memory_mode: (v) =>
              ["resident", "prefetch", "micro-fast", "micro"].includes(v),
            reference_mode: (v) => ["edit", "variation"].includes(v),
            strength: (v) => typeof v === "number" && v >= 0 && v <= 1,
            transparent: (v) => v === true,
          };
          const dropped = [];
          // A style implies the qwen model server-side, so qwen-only
          // fields belong with it even if model was left at h3.
          const qwenJob = body.model === "qwen" || !!style;
          for (const [field, ok] of Object.entries(qwenOnly)) {
            const v = input[field];
            if (v === undefined || v === null || v === "") continue;
            if (qwenJob && ok(v)) body[field] = v;
            else dropped.push(field);
          }
          if (references.length) body.references = references;

          // Opt-in prompt enhancement (session model or Qwen4 via the router, user's key). Any
          // failure or slowness falls back silently to the original prompt.
          let enhanceNote = "";
          if (input.enhance_prompt === true) {
            await context.progress({ status: "Enhancing the prompt…" });
            const sessionModel =
              context.extra?.model?.api?.id ||
              context.extra?.model?.id ||
              context.model?.id ||
              context.model?.modelID ||
              "";
            const enhanced = await enhancePrompt(
              String(input.prompt),
              context.signal,
              references.length > 0,
              sessionModel,
            );
            if (enhanced) {
              body.prompt = enhanced;
              const short = enhanced.length > 160 ? enhanced.slice(0, 157) + "…" : enhanced;
              enhanceNote = `prompt enhanced before rendering: "${short}"`;
            } else {
              enhanceNote = "prompt enhancer unavailable or slow; used the original prompt";
            }
          }

          const noteText = (extra) =>
            [
              extra,
              enhanceNote,
              ...dropped.map((f) => `${f} ignored (qwen-only, this ran on h3)`),
            ]
              .filter(Boolean)
              .map((n) => ` Note: ${n}.`)
              .join("");

          // 1. Submit the job.
          let job;
          try {
            const res = await request(`${IMG_API}/v1/jobs`, {
              method: "POST",
              headers: {
                Authorization: `Bearer ${KEY}`,
                "Content-Type": "application/json",
              },
              body: JSON.stringify(body),
              signal: context.signal,
            });
            job = await res.json();
          } catch (e) {
            return {
              content:
                `Could not submit the image job to the MTPLX host (${IMG_API}): ` +
                `${String(e).slice(0, 300)}. Check Tailscale is up and the host's ` +
                "image service is running (`tailscale serve status` on the host).",
            };
          }

          // 2. Poll until done/failed, surfacing queue position.
          let status = job;
          while (status.status === "queued" || status.status === "running") {
            if (Date.now() > deadline) {
              return {
                content:
                  `Job ${job.job_id} is still ${status.status} after ` +
                  `${IMG_TIMEOUT_MS / 60000} minutes; check back with ` +
                  `GET ${IMG_API}/v1/jobs/${job.job_id}, or stop it with the ` +
                  `cancel_image tool using job id ${job.job_id}.`,
              };
            }
            const pos =
              typeof status.position === "number" ? status.position : null;
            await context.progress({
              status:
                status.status === "running"
                  ? `${modelLabel} is generating your image…`
                  : `Waiting for ${modelLabel} (${pos === 0 ? "next in" : pos} in front of the queue)…`,
            });
            await sleep(IMG_POLL_MS);
            try {
              status = await pollStatus(IMG_API, job.job_id, context, deadline);
            } catch (e) {
              return { content: lostTouch(IMG_API, job.job_id, e) };
            }
          }

          if (status.status === "cancelled") {
            return {
              content:
                `Image job ${job.job_id} was cancelled — it no longer holds a ` +
                "slot in the queue. Resubmit if you still need the image.",
            };
          }
          if (status.status !== "done") {
            return {
              content: `Image job ${job.job_id} ${status.status}: ${status.error || "no further detail"}.`,
            };
          }

          // 3. Download the PNG to the requested path (default out dir).
          const outPath = resolveOutput(
            typeof input.output_path === "string" ? input.output_path.trim() : "",
            IMG_OUT_DIR,
            "h3",
            "png",
          );
          await mkdir(path.dirname(outPath), { recursive: true });
          await writeFile(outPath, await fetchResult(`${IMG_API}/v1/jobs/${job.job_id}/image`, context.signal));

          return {
            content:
              `Image saved to ${outPath} (${status.width}x${status.height}` +
              `${Number.isInteger(status.seed) ? `, seed ${status.seed}` : ""}).` +
              (Array.isArray(status.notes) && status.notes.length
                ? ` Note: ${status.notes.join("; ")}.`
                : "") +
              noteText(
                style
                  ? `style "${status.style || style}" applied on ` +
                    (status.model === "qwen"
                      ? "Qwen Image 2.1 turbo"
                      : "this job's model")
                  : "",
              ) +
              " Tell the user where it is. Do NOT open or read the image file unless " +
              "you know the current model accepts image input (many text-only " +
              "models reject it); to turn it into 3D, pass this path straight to " +
              "generate_3d, which needs no vision. " +
              "To refine this image, call generate_image again with " +
              "references=[this file] and a prompt describing only the change; " +
              "save to a new path so every version survives. " +
              `Generated by ${status.model === "qwen" ? "Qwen Image 2.1 turbo" : "MiniMax H3-Image"} on the MTPLX host.`,
            // (the notes are in the noteText above once; they were here a second time: review Q24)
          };
        },
      });

      editor.add({
        name: "cancel_image",
        description:
          "Cancel a queued or running MTPLX image job by its id (the id in " +
          "generate_image's progress messages and timeout output). A queued " +
          "job is dropped from the queue; a running job is stopped as soon as " +
          "its current step ends, freeing the GPU for whoever is next. Only " +
          "jobs started with the same key can be cancelled; if the id belongs " +
          "to another key, ask the user for the key that created it.",
        input: {
          type: "object",
          properties: {
            job_id: {
              type: "string",
              description:
                "Id of the image job to cancel, e.g. from a generate_image " +
                "timeout message like 'Job <id> is still queued...'.",
            },
          },
          required: ["job_id"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return {
              content:
                "Image generation is not configured: this plugin still holds the " +
                "__MTPLX_BASE__/__MTPLX_KEY__ placeholders. Run the MTPLX client " +
                "installer first.",
            };
          }
          const jobId = String(input.job_id || "").trim();
          if (!jobId) {
            return { content: "Provide the image job id to cancel." };
          }
          try {
            const job = await cancelJob(IMG_API, jobId, context.signal);
            if (job.status === "cancelled") {
              return {
                content:
                  `Image job ${jobId} is cancelled and no longer holds a ` +
                  "queue slot.",
              };
            }
            return {
              content:
                `Image job ${jobId} was not cancellable (status: ` +
                `${job.status}).` +
                (job.status === "done"
                  ? " It already finished; its image is still downloadable."
                  : " It may already have finished or stopped."),
            };
          } catch (e) {
            return {
              content:
                `Could not cancel image job ${jobId}: ` +
                `${String(e.message || e).slice(0, 300)}. The id may be wrong, ` +
                "the job may predate the host's cancel support, or the job " +
                "belongs to another key.",
            };
          }
        },
      });

      editor.add({
        name: "upscale_image",
        description:
          "Upscale an image on the MTPLX host with Real-ESRGAN (MLX): 2x or " +
          "4x, tiled so memory stays flat, alpha preserved. Takes a local " +
          "file path, submits an upscale job, waits, and saves the result to " +
          "a NEW file (the original is never modified). Typically tens of " +
          "seconds to a few minutes plus any queue wait. Best on generated " +
          "art and photos; it is not a substitute for re-generating at a " +
          "higher resolution when detail matters.",
        input: {
          type: "object",
          properties: {
            image: {
              type: "string",
              description: "Absolute path of the PNG/JPEG image to upscale.",
            },
            scale: {
              type: "integer",
              enum: [2, 4],
              description: "Upscale factor. Default 2.",
            },
            output_path: {
              type: "string",
              description:
                "Optional path to store the PNG. Absolute, or relative to the " +
                "home directory; ~ is expanded. A directory (or a path " +
                "without .png) gets a generated file name inside it. " +
                "Default: ~/.mtplx/h3-image-mlx/out.",
            },
          },
          required: ["image"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return {
              content:
                "Image generation is not configured: this plugin still holds the " +
                "__MTPLX_BASE__/__MTPLX_KEY__ placeholders. Run the MTPLX client " +
                "installer first.",
            };
          }
          const srcPath = input.image
            ? path.resolve(os.homedir(), String(input.image).replace(/^~/, os.homedir()))
            : "";
          if (!srcPath || !existsSync(srcPath)) {
            return { content: `Image not found: ${srcPath || "(no path given)"}` };
          }
          const scale = input.scale === 4 ? 4 : 2;
          let inlined;
          try {
            inlined = await inlineImage(srcPath);
          } catch (e) {
            return { content: String(e.message || e) };
          }
          const deadline = Date.now() + IMG_TIMEOUT_MS;
          let job;
          try {
            const res = await request(`${IMG_API}/v1/jobs`, {
              method: "POST",
              headers: {
                Authorization: `Bearer ${KEY}`,
                "Content-Type": "application/json",
              },
              body: JSON.stringify({
                operation: "upscale",
                scale,
                image_base64: inlined.data_base64,
              }),
              signal: context.signal,
            });
            job = await res.json();
          } catch (e) {
            return {
              content:
                `Could not submit the upscale job to the MTPLX host ` +
                `(${IMG_API}): ${String(e).slice(0, 300)}.`,
            };
          }
          if (job.error) {
            return { content: `Upscale job refused: ${job.error.message || JSON.stringify(job.error)}` };
          }
          let status = job;
          while (status.status === "queued" || status.status === "running") {
            if (Date.now() > deadline) {
              return {
                content:
                  `Upscale job ${job.job_id} is still ${status.status} after ` +
                  `${IMG_TIMEOUT_MS / 3600000} h. Poll GET /image/v1/jobs/` +
                  `${job.job_id} or cancel it with the cancel_image tool.`,
              };
            }
            const pos = Number(status.position) || 0;
            await context.progress({
              status:
                status.status === "running"
                  ? `Upscaling ${scale}x…`
                  : `Waiting for the upscaler (${pos === 0 ? "next in" : pos} in front of the queue)…`,
            });
            await new Promise((r) => setTimeout(r, status.status === "running" ? 5000 : 10000));
            try {
              // with the key: without it every poll was a 401 and the tool failed
              status = await pollStatus(IMG_API, job.job_id, context, deadline);
            } catch (e) {
              return { content: lostTouch(IMG_API, job.job_id, e) };
            }
          }
          if (status.status !== "done") {
            return {
              content: `Upscale job ${job.job_id} ${status.status}: ${status.error || "no further detail"}.`,
            };
          }
          const outPath = resolveOutput(
            typeof input.output_path === "string" ? input.output_path.trim() : "",
            IMG_OUT_DIR,
            "upscaled",
            "png",
          );
          await mkdir(path.dirname(outPath), { recursive: true });
          await writeFile(outPath, await fetchResult(`${IMG_API}/v1/jobs/${job.job_id}/image`, context.signal));
          return {
            content:
              `Upscaled ${scale}x saved to ${outPath} from ${srcPath}. ` +
              "The original is untouched. Tell the user where it is; do not " +
              "open the image unless the current model accepts image input. " +
              "Upscaled by Real-ESRGAN (MLX) on the MTPLX host.",
          };
        },
      });

      editor.add({
        name: "generate_video",
        description:
          "Generate a short video clip (5 seconds, video + audio) with " +
          "MiniMax H3-Video, generated on the MTPLX host over the tailnet. " +
          "Expensive: a full render takes roughly 1.5-2.5 h (plus queue " +
          "time). The render itself is hands-free: once submitted it runs on " +
          "the host, survives session restarts via the job id, and the user " +
          "never needs to babysit it. Recommended gates BEFORE the full " +
          "render: make a keyframe with generate_image, check it with " +
          "review_image (artifacts, likeness), then optionally `preview: " +
          "true` (~15-30 min draft) to approve motion and identity-in-motion. " +
          "If the user has pre-approved, or says 'just run it', run those " +
          "gates yourself (decide from review_image's verdict) and report " +
          "back at the end — do not wait at each one. Only ask the user " +
          "mid-flow when the review verdict is bad and you need a new " +
          "direction. Returns the path of the saved MP4.",
        input: {
          type: "object",
          properties: {
            prompt: {
              type: "string",
              description:
                "Describe the clip to generate, or the edit to apply when a keyframe is given. " +
                "Be concrete: subject, motion, camera, style, sound.",
            },
            canvas: {
              type: "string",
              enum: ["16x9", "9x16", "1x1", "4x3", "3x4"],
              description:
                "Aspect ratio. H3 is trained for a 768-pixel short edge, so " +
                "16x9 renders 1344x768 etc. Default 16x9.",
            },
            keyframe: {
              type: "string",
              description:
                "Optional absolute path to an image to animate. Provide when " +
                "the task is to animate an existing picture rather than a " +
                "fresh generation.",
            },
            keyframe_anchor: {
              type: "string",
              enum: ["first", "last"],
              description:
                "Whether the keyframe is the first or last frame of the clip. Default first.",
            },
            seed: {
              type: "integer",
              description: "Optional seed for reproducible output.",
            },
            preview: {
              type: "boolean",
              description:
                "Draft render on a half-size canvas (~15-30 min, still " +
                "queues behind running jobs) to approve motion, gait and " +
                "identity-in-motion before committing to the full render. " +
                "Draft-grade sharpness is expected — approve the clip, not " +
                "the pixels. Default false.",
            },
            output_path: {
              type: "string",
              description:
                "Optional path to store the MP4. Absolute, or relative to the " +
                "home directory; ~ is expanded. If it names a directory (or " +
                "has no .mp4 extension), the file gets a generated name inside " +
                "it; if it ends in .mp4 it is used as the file name. " +
                "Default: ~/.mtplx/h3-video-mlx/out/.",
            },
          },
          required: ["prompt"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return {
              content:
                "Video generation is not configured: this plugin still holds the " +
                "__MTPLX_BASE__/__MTPLX_KEY__ placeholders. Run the MTPLX client " +
                "installer, or edit ~/.config/opencode/plugins/mtplx-image-generation/index.js " +
                "and replace them with your host URL and mtr_ key.",
            };
          }

          const body = {
            prompt: String(input.prompt),
            canvas: ["16x9", "9x16", "1x1", "4x3", "3x4"].includes(input.canvas)
              ? input.canvas
              : "16x9",
          };
          if (Number.isInteger(input.seed)) body.seed = input.seed;
          if (input.preview === true) body.preview = true;

          // Keyframe editing: inline the image as base64 for the host.
          if (typeof input.keyframe === "string" && input.keyframe.trim()) {
            const kfPath = path.resolve(
              os.homedir(),
              input.keyframe.trim().replace(/^~/, os.homedir()),
            );
            if (!existsSync(kfPath)) {
              return { content: `Keyframe image not found: ${kfPath}` };
            }
            try {
              body.keyframe = await inlineImage(kfPath);
            } catch (e) {
              return { content: String(e.message || e) };
            }
            body.keyframe_anchor =
              input.keyframe_anchor === "last" ? "last" : "first";
          }

          // 1. Submit the job.
          let job;
          try {
            const res = await request(`${VID_API}/v1/jobs`, {
              method: "POST",
              headers: {
                Authorization: `Bearer ${KEY}`,
                "Content-Type": "application/json",
              },
              body: JSON.stringify(body),
              signal: context.signal,
            });
            job = await res.json();
          } catch (e) {
            return {
              content:
                `Could not submit the video job to the MTPLX host (${VID_API}): ` +
                `${String(e).slice(0, 300)}. Check Tailscale is up and the host's ` +
                "video service is running (`tailscale serve status` on the host).",
            };
          }

          // 2. Poll until done/failed; video jobs run for hours, so poll
          // coarsely and give up only after the host's own job timeout.
          let status = job;
          const deadline = Date.now() + VID_TIMEOUT_MS;
          while (status.status === "queued" || status.status === "running") {
            if (Date.now() > deadline) {
              return {
                content:
                  `Job ${job.job_id} is still ${status.status} after ` +
                  `${VID_TIMEOUT_MS / 60000} minutes; check back with ` +
                  `GET ${VID_API}/v1/jobs/${job.job_id}.`,
              };
            }
            const pos =
              typeof status.position === "number" ? status.position : null;
            await context.progress({
              status:
                status.status === "running"
                  ? "H3-Video is generating your clip (expect ~2.5 h)…"
                  : `Waiting for H3-Video (${pos === 0 ? "next in" : pos} in front of the queue)…`,
            });
            await sleep(VID_POLL_MS);
            try {
              status = await pollStatus(VID_API, job.job_id, context, deadline);
            } catch (e) {
              return { content: lostTouch(VID_API, job.job_id, e) };
            }
          }

          if (status.status !== "done") {
            return {
              content: `Video job ${job.job_id} ${status.status}: ${status.error || "no further detail"}.`,
            };
          }

          // 3. Download the MP4 to the requested path (default out dir).
          const outPath = resolveOutput(
            typeof input.output_path === "string" ? input.output_path.trim() : "",
            VID_OUT_DIR,
            "h3-video",
            "mp4",
          );
          await mkdir(path.dirname(outPath), { recursive: true });
          await writeFile(outPath, await fetchResult(`${VID_API}/v1/jobs/${job.job_id}/video`, context.signal));

          // Companion first-frame PNG (host-extracted): a still a vision
          // model can check the clip with, instead of the whole MP4.
          let framePath = "";
          if (status.frame) {
            const cand = outPath.replace(/\.mp4$/i, "") + "-frame.png";
            try {
              const fRes = await fetch(
                `${VID_API}/v1/jobs/${job.job_id}/frame`,
                { headers: { Authorization: `Bearer ${KEY}` }, signal: context.signal },
              );
              if (fRes.ok) {
                await writeFile(cand, Buffer.from(await fRes.arrayBuffer()));
                framePath = cand;
              }
            } catch {
              /* frame is a convenience copy; the MP4 is the result */
            }
          }

          return {
            content:
              `Video saved to ${outPath} (${status.duration || 5}s, ` +
              `${status.canvas || "16x9"}` +
              (status.preview ? ", DRAFT preview: draft-grade sharpness " +
               "is expected — this approves motion, not final quality" : "") +
              `${Number.isInteger(status.seed) ? `, seed ${status.seed}` : ""}). ` +
              (framePath
                ? `First frame also saved to ${framePath} — read or attach ` +
                  "that PNG (not the MP4) if you need to look at the clip. "
                : "") +
              "Tell the user where the video is; do not try to read the MP4 " +
              "as text. Powered by MiniMax-H3-Video.",
          };
        },
      });

      editor.add({
        name: "review_image",
        description:
          "Have one of the MTPLX host's vision models look at an image and write a review. " +
          "Use it when your current model cannot see images, or for the standard keyframe " +
          "check before expensive work: review a keyframe (artifacts, likeness, usability) " +
          "BEFORE firing an hours-long generate_video, or check the first frame a finished " +
          "video left behind. (If your current model can see images, you can also just look " +
          "at the file yourself.) Pass a local file path, or a ComfyUI result/upload handle " +
          "(job:<id>/<file>, upload:<id>/<file>) as-is: no download needed. Optionally a " +
          "second image as `reference` to also score likeness 0-10. The default rubric ends " +
          "the reply with `VERDICT: ok|problem <detail>`; with a reference, " +
          "`ARTIFACTS: ok|problem <detail>; LIKENESS: <0-10>`. The host uses a vision model " +
          "that is already loaded when it can, so it is usually quick; a cold load takes up to " +
          "a minute or two. Asking the same review twice within 10 minutes returns the first " +
          "answer, so do not send duplicates. It does not wait in the image queue.",
        input: {
          type: "object",
          properties: {
            image: {
              type: "string",
              description:
                "The image to review: an absolute path (relative paths resolve from the " +
                "home directory; ~ is expanded), or a ComfyUI handle job:<id>/<file> / " +
                "upload:<id>/<file> exactly as the comfyui tools returned it.",
            },
            reference: {
              type: "string",
              description:
                "Optional reference image (e.g. a portrait the user provided), as a path or " +
                "a handle; the review then also scores likeness 0-10.",
            },
            question: {
              type: "string",
              description:
                "Optional review prompt replacing the default rubric " +
                "(keep it short, e.g. 'does the sign text read HOTEL?').",
            },
          },
          required: ["image"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return {
              content:
                "Image review is not configured: this plugin still holds the " +
                "__MTPLX_BASE__/__MTPLX_KEY__ placeholders. Run the MTPLX " +
                "client installer, or edit " +
                "~/.config/opencode/plugins/mtplx-image-generation/index.js " +
                "and replace them with your host URL and mtr_ key.",
            };
          }
          const resolveIn = (p) =>
            path.resolve(
              os.homedir(),
              String(p).trim().replace(/^~/, os.homedir()),
            );
          // A ComfyUI result or upload stays on the host: send the handle, not the bytes.
          const isHandle = (v) => COMFY_HANDLE.test(String(v || "").trim());
          const body = {};
          try {
            if (isHandle(input.image)) {
              body.image_handle = String(input.image).trim();
            } else {
              const imgPath = resolveIn(input.image);
              if (!existsSync(imgPath)) {
                return { content: `Image not found: ${imgPath}` };
              }
              body.image_base64 = (await inlineImage(imgPath)).data_base64;
            }
            if (typeof input.reference === "string" && input.reference.trim()) {
              if (isHandle(input.reference)) {
                body.reference_handle = input.reference.trim();
              } else {
                const refPath = resolveIn(input.reference);
                if (!existsSync(refPath)) {
                  return { content: `Reference image not found: ${refPath}` };
                }
                body.reference_base64 = (await inlineImage(refPath)).data_base64;
              }
            }
          } catch (e) {
            return { content: String(e.message || e) };
          }
          if (typeof input.question === "string" && input.question.trim()) {
            body.question = input.question.trim();
          }
          await context.progress({
            status:
              "Asking the MTPLX host's vision model to review the image " +
              "(quick if a vision model is loaded, up to a minute or two if not)…",
          });
          let out;
          try {
            const res = await request(`${IMG_API}/v1/review`, {
              method: "POST",
              headers: {
                Authorization: `Bearer ${KEY}`,
                "Content-Type": "application/json",
              },
              body: JSON.stringify(body),
              signal: context.signal,
            });
            out = await res.json();
          } catch (e) {
            return {
              content:
                `Could not review the image on the MTPLX host (${IMG_API}): ` +
                `${String(e).slice(0, 300)}. Check Tailscale is up and the ` +
                "host's image service is running.",
            };
          }
          return {
            content:
              `Vision review (${out.model}${out.cached ? ", same answer as a moment ago" : ""}):\n${out.review}` +
              (out.truncated
                ? "\n(reply hit the token budget — retry with a shorter question)"
                : ""),
          };
        },
      });

      editor.add({
        name: "generate_3d",
        description:
          "Turn a photo or picture of an object into a textured 3D model " +
          "(GLB) with Microsoft TRELLIS.2-4B, generated on the MTPLX host " +
          "over the tailnet. Takes roughly 3-10 minutes (more at higher " +
          "resolution or if the queue is busy) and returns the path of the " +
          "saved .glb. Works best on a single object on a plain background. " +
          "Takes the image by file path (e.g. the path generate_image returned); " +
          "you do not need to look at or read the image, so it works even when " +
          "the current model has no vision.",
        input: {
          type: "object",
          properties: {
            image: {
              type: "string",
              description:
                "Absolute path to the input image file (PNG, JPEG or WebP); just pass " +
                "the path, never read or attach the image first. " +
                "Relative paths resolve from the home directory; ~ is expanded.",
            },
            pipeline_type: {
              type: "string",
              enum: ["512", "1024", "1024_cascade"],
              description:
                "Resolution. 512 (default) is fastest; 1024 and 1024_cascade " +
                "give denser geometry and take roughly 8+ minutes.",
            },
            texture_size: {
              type: "integer",
              enum: [512, 1024, 2048],
              description: "PBR texture resolution. Default 1024.",
            },
            texture: {
              type: "boolean",
              description: "Bake textures (default true). False exports geometry only.",
            },
            steps: {
              type: "integer",
              description: "Optional sampler steps, 4-50 (default ~12; 8 is faster).",
            },
            seed: {
              type: "integer",
              description: "Optional seed for reproducible output (default 42).",
            },
            output_path: {
              type: "string",
              description:
                "Optional path to store the GLB. Absolute, or relative to the " +
                "home directory; ~ is expanded. A directory (or a path without " +
                ".glb) gets a generated file name inside it. " +
                "Default: ~/.mtplx/trellis-silicon/out/.",
            },
          },
          required: ["image"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return {
              content:
                "3D generation is not configured: this plugin still holds the " +
                "__MTPLX_BASE__/__MTPLX_KEY__ placeholders. Run the MTPLX client " +
                "installer, or edit ~/.config/opencode/plugins/mtplx-image-generation/index.js " +
                "and replace them with your host URL and mtr_ key.",
            };
          }

          const imgPath = path.resolve(
            os.homedir(),
            String(input.image || "").trim().replace(/^~/, os.homedir()),
          );
          if (!input.image || !existsSync(imgPath)) {
            return { content: `Input image not found: ${imgPath}` };
          }
          const body = {};
          try {
            body.image_base64 = (await inlineImage(imgPath)).data_base64;
          } catch (e) {
            return { content: String(e.message || e) };
          }
          if (["512", "1024", "1024_cascade"].includes(input.pipeline_type))
            body.pipeline_type = input.pipeline_type;
          if ([512, 1024, 2048].includes(input.texture_size))
            body.texture_size = input.texture_size;
          if (typeof input.texture === "boolean") body.texture = input.texture;
          if (Number.isInteger(input.steps)) body.steps = input.steps;
          if (Number.isInteger(input.seed)) body.seed = input.seed;

          let job;
          try {
            const res = await request(`${T3D_API}/v1/jobs`, {
              method: "POST",
              headers: {
                Authorization: `Bearer ${KEY}`,
                "Content-Type": "application/json",
              },
              body: JSON.stringify(body),
              signal: context.signal,
            });
            job = await res.json();
          } catch (e) {
            return {
              content:
                `Could not submit the 3D job to the MTPLX host (${T3D_API}): ` +
                `${String(e).slice(0, 300)}. Check Tailscale is up and the host's ` +
                "3D service is running and set up.",
            };
          }

          let status = job;
          const deadline = Date.now() + T3D_TIMEOUT_MS;
          while (status.status === "queued" || status.status === "running") {
            if (Date.now() > deadline) {
              return {
                content:
                  `Job ${job.job_id} is still ${status.status} after ` +
                  `${T3D_TIMEOUT_MS / 60000} minutes; check back with ` +
                  `GET ${T3D_API}/v1/jobs/${job.job_id}.`,
              };
            }
            const pos =
              typeof status.position === "number" ? status.position : null;
            await context.progress({
              status:
                status.status === "running"
                  ? "TRELLIS.2 is building your 3D model…"
                  : `Waiting for TRELLIS.2 (${pos === 0 ? "next in" : pos} in front of the queue)…`,
            });
            await sleep(T3D_POLL_MS);
            try {
              status = await pollStatus(T3D_API, job.job_id, context, deadline);
            } catch (e) {
              return { content: lostTouch(T3D_API, job.job_id, e) };
            }
          }

          if (status.status !== "done") {
            return {
              content: `3D job ${job.job_id} ${status.status}: ${status.error || "no further detail"}.`,
            };
          }

          const outPath = resolveOutput(
            typeof input.output_path === "string" ? input.output_path.trim() : "",
            T3D_OUT_DIR,
            "trellis",
            "glb",
          );
          await mkdir(path.dirname(outPath), { recursive: true });
          await writeFile(outPath, await fetchResult(`${T3D_API}/v1/jobs/${job.job_id}/model`, context.signal));

          return {
            content:
              `3D model saved to ${outPath} (${status.pipeline_type || "512"} ` +
              `pipeline, ${status.texture_size || 1024}px textures` +
              `${Number.isInteger(status.seed) ? `, seed ${status.seed}` : ""}). ` +
              "Tell the user where the file is; open it in any GLB viewer " +
              "(Blender, macOS Quick Look, https://gltf-viewer.donmccurdy.com). " +
              "Powered by Microsoft TRELLIS.2-4B.",
          };
        },
      });

      editor.add({
        name: "comfy_download",
        description:
          "Save the result files of a ComfyUI kit job (the `comfyui` tools) onto " +
          "THIS machine. Those tools only return handles like job:<id>/<file> " +
          "because the images are generated and kept sealed on the host; call " +
          "this with the job_id (all files of the job) or one handle to download " +
          "them with your key and get the local paths. Do this as soon as a " +
          "job is done: the host deletes results about an hour after you " +
          "download them (48 hours at the latest).",
        input: {
          type: "object",
          properties: {
            job_id: {
              type: "string",
              description: "Job id from run_workflow / get_job_status; downloads every output file.",
            },
            handle: {
              type: "string",
              description: "One file, as job:<id>/<file> (instead of job_id).",
            },
            output_dir: {
              type: "string",
              description:
                "Folder to save into (absolute, or relative to the home directory; ~ is " +
                "expanded). Default ~/.mtplx/comfy-out/.",
            },
          },
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return { content: "The MTPLX client is not installed: re-run the installer." };
          }
          const want = typeof input.output_dir === "string" ? input.output_dir.trim() : "";
          const dir = want
            ? path.resolve(os.homedir(), want.replace(/^~/, os.homedir()))
            : COMFY_OUT_DIR;
          let files = [];
          try {
            if (typeof input.handle === "string" && input.handle) {
              const m = COMFY_HANDLE.exec(input.handle.trim());
              if (!m || m[1] !== "job") throw new Error("handle must look like job:<id>/<file>");
              files = [{ job: m[2], name: m[3] }];
            } else if (typeof input.job_id === "string" && input.job_id) {
              const id = input.job_id.trim().replace(/[^A-Za-z0-9-]/g, "");
              const res = await comfyFetch(`${COMFY_API}/v1/jobs/${id}`, { signal: context.signal });
              const info = await res.json();
              if (info.status !== "done" && !(info.files || []).length) {
                return {
                  content: `Job ${id} is ${info.status || "not finished"}; it has no files yet. Wait for it with wait_for_job, then call this again.`,
                };
              }
              files = (info.files || []).map((f) => ({ job: id, name: f.name }));
            } else {
              return { content: "Give a job_id or a handle." };
            }
            if (!files.length) return { content: "That job produced no files." };
            await mkdir(dir, { recursive: true });
            const saved = [];
            for (const f of files) {
              const res = await comfyFetch(
                `${COMFY_API}/v1/jobs/${f.job}/files/${encodeURIComponent(f.name)}`,
                { signal: context.signal },
              );
              let dest = path.join(dir, safeName(f.name));
              if (existsSync(dest)) {
                const ext = path.extname(dest);
                dest = path.join(dir, `${path.basename(dest, ext)}-${f.job}${ext}`);
              }
              await writeFile(dest, Buffer.from(await res.arrayBuffer()));
              saved.push(dest);
            }
            return {
              content:
                `Saved ${saved.length} file${saved.length === 1 ? "" : "s"}:\n` +
                saved.join("\n") +
                "\nTell the user where they are. They are decrypted copies on this machine; " +
                "the host keeps the sealed originals for about an hour.",
            };
          } catch (e) {
            return { content: `Download failed: ${String(e.message || e).slice(0, 300)}` };
          }
        },
      });

      editor.add({
        name: "comfy_upload",
        description:
          "Send a local image to the host so the ComfyUI kit tools can use it as an " +
          "input (editing, inspiration, masks, upscaling). The kit cannot read files on " +
          "this machine; this uploads the image sealed to your key and returns a handle " +
          "like upload:<id>/<file>. Pass that handle as image_path (or in a list of " +
          "images) to run_workflow / run_preset / postprocess_saved_output. Result " +
          "handles from earlier jobs (job:<id>/<file>) work the same way, no upload needed.",
        input: {
          type: "object",
          properties: {
            path: {
              type: "string",
              description: "Local image file (PNG, JPEG, WebP, AVIF; up to 50 MB). ~ is expanded.",
            },
          },
          required: ["path"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return { content: "The MTPLX client is not installed: re-run the installer." };
          }
          try {
            const file = path.resolve(
              os.homedir(),
              String(input.path || "").trim().replace(/^~/, os.homedir()),
            );
            const data = await readFile(file);
            if (data.length > 50 * 1024 * 1024) throw new Error("larger than 50 MB");
            const res = await comfyFetch(
              `${COMFY_API}/v1/uploads?name=${encodeURIComponent(safeName(file))}`,
              {
                method: "POST",
                headers: { "Content-Type": "application/octet-stream" },
                body: data,
                signal: context.signal,
              },
            );
            const out = await res.json();
            return {
              content:
                `Uploaded ${path.basename(file)} (${out.bytes} bytes), sealed to your key. ` +
                `Handle: ${out.handle}\nUse it as image_path in the comfyui tools. ` +
                "The host deletes uploads after 24 hours.",
            };
          } catch (e) {
            return { content: `Upload failed: ${String(e.message || e).slice(0, 300)}` };
          }
        },
      });

      editor.add({
        name: "studio_upload",
        description:
          "Send a local file to the host so the `studio` tools can use it: audio or video to " +
          "transcribe (transcribe, look_at_video, smooth_video), an image or PDF to read " +
          "(read_text), or a voice recording to copy (speak's reference_audio). Studio cannot " +
          "read files on this machine; this uploads the file sealed to your key and returns a " +
          "handle like upload:<id>/<file> to pass as that argument. Results of earlier studio " +
          "jobs (job:<id>/<file>) work the same way, no upload needed.",
        input: {
          type: "object",
          properties: {
            path: {
              type: "string",
              description: "Local file (audio, video, image or PDF; up to 200 MB). ~ is expanded.",
            },
          },
          required: ["path"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return { content: "The MTPLX client is not installed: re-run the installer." };
          }
          try {
            const file = path.resolve(
              os.homedir(),
              String(input.path || "").trim().replace(/^~/, os.homedir()),
            );
            const data = await readFile(file);
            if (data.length > 200 * 1024 * 1024) throw new Error("larger than 200 MB");
            const res = await comfyFetch(
              `${STUDIO_API}/v1/uploads?name=${encodeURIComponent(safeName(file))}`,
              {
                method: "POST",
                headers: { "Content-Type": "application/octet-stream" },
                body: data,
                signal: context.signal,
              },
            );
            const out = await res.json();
            return {
              content:
                `Uploaded ${path.basename(file)} (${out.bytes} bytes), sealed to your key. ` +
                `Handle: ${out.handle}\nPass it to the studio tool as the file argument. ` +
                "The host deletes uploads after 24 hours.",
            };
          } catch (e) {
            return { content: `Upload failed: ${String(e.message || e).slice(0, 300)}` };
          }
        },
      });

      editor.add({
        name: "studio_download",
        description:
          "Save the result files of a studio job (speech, sound, music, transcripts, read " +
          "text, smoothed video) onto THIS machine. The studio tools return links and handles " +
          "like job:<id>/<file> because results are kept sealed on the host; call this with " +
          "the job id (all its files) or one handle to download them with your key and get " +
          "the local paths. Do it soon after the job is done: the host deletes results about " +
          "an hour after you download them (48 hours at the latest).",
        input: {
          type: "object",
          properties: {
            job_id: { type: "string", description: "Job id (st_…) from a studio tool or get_job; every file." },
            handle: { type: "string", description: "One file, as job:<id>/<file> (instead of job_id)." },
            output_dir: {
              type: "string",
              description:
                "Folder to save into (absolute, or relative to the home directory; ~ is " +
                "expanded). Default ~/.mtplx/studio-out/.",
            },
          },
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return { content: "The MTPLX client is not installed: re-run the installer." };
          }
          const want = typeof input.output_dir === "string" ? input.output_dir.trim() : "";
          const dir = want
            ? path.resolve(os.homedir(), want.replace(/^~/, os.homedir()))
            : STUDIO_OUT_DIR;
          let files = [];
          try {
            if (typeof input.handle === "string" && input.handle) {
              const m = STUDIO_HANDLE.exec(input.handle.trim());
              if (!m) throw new Error("handle must look like job:<id>/<file>");
              files = [{ job: `st_${m[1]}`, name: m[2] }];
            } else if (typeof input.job_id === "string" && input.job_id) {
              const hex = input.job_id.trim().replace(/^st_/, "").replace(/[^a-f0-9]/g, "");
              const id = `st_${hex}`;
              const res = await comfyFetch(`${STUDIO_API}/v1/jobs/${id}`, { signal: context.signal });
              const info = await res.json();
              if (info.status !== "done") {
                return {
                  content: `Job ${id} is ${info.status || "not finished"}${info.error ? `: ${info.error}` : ""}; ` +
                    "it has no files yet. Wait for it with get_job, then call this again.",
                };
              }
              files = (info.files || []).map((f) => ({ job: id, name: f.name }));
            } else {
              return { content: "Give a job_id or a handle." };
            }
            if (!files.length) return { content: "That job has no files (its answer is in the tool result)." };
            await mkdir(dir, { recursive: true });
            const saved = [];
            for (const f of files) {
              const res = await comfyFetch(
                `${STUDIO_API}/v1/jobs/${f.job}/files/${encodeURIComponent(f.name)}`,
                { signal: context.signal },
              );
              let dest = path.join(dir, safeName(f.name));
              if (existsSync(dest)) {
                const ext = path.extname(dest);
                dest = path.join(dir, `${path.basename(dest, ext)}-${f.job}${ext}`);
              }
              await writeFile(dest, Buffer.from(await res.arrayBuffer()));
              saved.push(dest);
            }
            return {
              content:
                `Saved ${saved.length} file${saved.length === 1 ? "" : "s"}:\n` +
                saved.join("\n") +
                "\nTell the user where they are. They are decrypted copies on this machine; " +
                "the host keeps the sealed originals for about an hour.",
            };
          } catch (e) {
            return { content: `Download failed: ${String(e.message || e).slice(0, 300)}` };
          }
        },
      });
    });
  },
});
MTPLX_IMG_INDEX

  cat > "$IMAGE_PLUGIN_DIR/package.json" <<'MTPLX_IMG_PKG'
{
  "name": "mtplx-image-generation",
  "private": true,
  "type": "module",
  "main": "./index.js",
  "exports": {
    ".": "./index.js"
  }
}
MTPLX_IMG_PKG

  # Point the plugin at this host, with this user's key.
  fill_placeholders "$IMAGE_PLUGIN_DIR/index.js"
  if grep -q '__MTPLX_' "$IMAGE_PLUGIN_DIR/index.js"; then
    err "placeholder substitution failed in the image plugin."
    exit 1
  fi
  ok "plugin written to $IMAGE_PLUGIN_DIR (host: $BASE/image + $BASE/video)"
else
  info "--skip-image: image-generation plugin not installed."
fi

# >>> memory plugin (a copy of plugins/mtplx-memory/: run embed.py after editing it)
# Memory is opt-in: the plugin registers no tools until the person runs /memory on in
# OpenCode. The home base is a separate setup (mtplx-homebase-install.sh).
MEMORY_PLUGIN_DIR="$HOME/.config/opencode/plugins/mtplx-memory"
mkdir -p "$MEMORY_PLUGIN_DIR"
cat > "$MEMORY_PLUGIN_DIR/index.js" <<'MTPLX_MEM_INDEX'
// MTPLX memory (opt-in): things you ask the agent to remember, kept on YOUR machine.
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
// Where memory lives: plain files you can edit by hand, ~/.mtplx/memory/profile.md and
// ~/.mtplx/memory/notes/<name>.md on this computer, or on your home base after
// `/memory home https://<machine>.<tailnet>.ts.net` (saved in ~/.mtplx/client-state.json).
// A home base is set up separately, with mtplx-homebase-install.sh on an always-on Mac;
// this plugin only talks to it. The shared host never stores memory: a note reaches it
// only inside a chat, like anything you type, and it is gone when the request ends.
//
// Speed rule: memory_recall's answer becomes part of the conversation, so the profile a
// conversation started with stays the same until it ends and the host keeps reusing its
// prompt cache. memory_save changes therefore apply from the next conversation.
//
// The home base is asked with a code made from your key (SHA-256 of "mtplx-home:" + key),
// never the key itself, so your key still goes only to the shared host. It is not the plain
// hash of the key, because the host stores that, and a home base may be on the internet. The MTPLX installer fills in KEY below
// (it is only needed for a home base; memory on this computer works without it).
import { createHash } from "node:crypto";
import { mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

import { Plugin } from "@opencode/plugin";

const KEY = "__MTPLX_KEY__"; // your mtr_... key (only its hash leaves this computer)
const STATE_FILE = path.join(os.homedir(), ".mtplx", "client-state.json");
const MEM_DIR = path.join(os.homedir(), ".mtplx", "memory");
const NOTES_DIR = path.join(MEM_DIR, "notes");
const PROFILE_FILE = path.join(MEM_DIR, "profile.md");
// A note's history: the lines the home base tidied out of it, word for word and dated (mtplx-assist.py history_*).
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
const keySet = () => !KEY.includes("__MTPLX_");

// ------------------------------------------------------------------ note format
// A note file: "# Title" on the first line, a blank line, then short facts ("- ...").
// The same format is used by the home base (mtplx-assist.py) and the chat page.

// "con", "nul", ... name devices on Windows, not files: the same rule as mtplx-assist.py (audit H13)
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
  if (!keySet()) throw new Error("the MTPLX installer has not filled in your key: run it again");
  const res = await fetch(homeBase() + route, {
    method,
    headers: { Authorization: `Bearer ${homeToken()}`, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(8000),
  });
  if (res.status === 429) throw new Error("the home base locked out this computer for 15 minutes after wrong keys");
  if (res.status === 401 || res.status === 403) {
    const why = await res.json().catch(() => ({}));
    throw new Error(why?.update ? "the MTPLX plugin is out of date: run the client installer with --update"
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
const where = () => (homeBase() ? `your home base (${homeBase()})` : "~/.mtplx/memory on this computer");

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
  throw new Error("[mtplx] " + text);
};

// /memory home <address> | off: use a home base from this computer (any OS), or stop.
async function homeCommand(arg) {
  const url = String(arg || "").trim().replace(/\/+$/, "");
  if (!url) {
    say(
      homeBase()
        ? `this computer uses your home base at ${homeBase()}. /memory home off goes back to ~/.mtplx/memory on this computer.`
        : "memory is in ~/.mtplx/memory on this computer. To use your home base instead: /memory home https://<computer>.<tailnet>.ts.net"
    );
  }
  if (/^(off|none)$/i.test(url)) {
    writeState({ homeBase: "" });
    say("this computer no longer uses a home base: memory is in ~/.mtplx/memory again (what is on the home base stays there). Restart OpenCode to apply it.");
  }
  if (!/^https:\/\/[^\s/]+$/i.test(url)) say("give the address like https://<computer>.<tailnet>.ts.net");
  if (!keySet()) say("the MTPLX installer has not filled in your key: run it again");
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
                     : "that home base did not accept your key: it belongs to someone else, or it needs updating (run mtplx-homebase-install.sh on it again)");
  }
  if (!res.ok || info?.app !== "mtplx-home") say(`${url} is not an MTPLX home base (it answered HTTP ${res.status})`);
  writeState({ homeBase: url });
  say(`this computer now uses your home base at ${url}. Restart OpenCode to apply it.${memoryOn() ? "" : " Memory itself is still off: /memory on."}`);
}

export default Plugin.define({
  id: "mtplx.memory",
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
                `\nProject notes (look one up with memory_search when a task is about it):\n${notes}\n\n` +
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
          "Save one short fact to the user's memory, for future conversations. Save when they ask you to " +
          "remember something, and also on your own when you learn something lasting: who they are (work, " +
          "where they live, languages), how they want you to work, or an ongoing project and its key " +
          "decisions (use `note`). Do not save one-off requests, guesses or things already saved; never " +
          "passwords, keys or other secrets. Memory is not a log: don't save day-by-day entries, running " +
          "totals or each update of a list or status (keep those in the project's files), only what lasts (a " +
          "target, a rule, a decision, the current plan). At most 2 saves per reply. Each time you save, tell the user in one short line what you " +
          "saved, so they can ask you to forget it. Without `note` it goes in their profile (who they are, how " +
          "they like answers); with `note` it goes in that project's note, created if needed. When something " +
          "saved has changed (a plan, a status, a list), don't save another copy: pass `replaces` with words " +
          "from the old line, and the new version takes its place. A note holds 4,000 characters, the profile " +
          "1,600. Saved facts apply from the next conversation.",
        input: {
          type: "object",
          properties: {
            fact: { type: "string", description: "One short fact, in plain words." },
            note: { type: "string", description: "Project name, for a fact about a project. Omit for the profile." },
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
MTPLX_MEM_INDEX
cat > "$MEMORY_PLUGIN_DIR/package.json" <<'MTPLX_MEM_PKG'
{
  "name": "mtplx-memory",
  "private": true,
  "type": "module",
  "main": "./index.js",
  "exports": {
    ".": "./index.js"
  }
}
MTPLX_MEM_PKG
fill_placeholders "$MEMORY_PLUGIN_DIR/index.js"
if grep -q '"__MTPLX_KEY__"' "$MEMORY_PLUGIN_DIR/index.js"; then
  err "placeholder substitution failed in the memory plugin."
  exit 1
fi
# the plugin files that hold the key: readable by this account only
chmod 600 "$MEMORY_PLUGIN_DIR/index.js" "$PLUGIN_DIR/resumable.js" 2>/dev/null || true
if [ -f "$IMAGE_PLUGIN_DIR/index.js" ]; then chmod 600 "$IMAGE_PLUGIN_DIR/index.js"; fi
umask "$MTPLX_OLD_UMASK"
ok "memory plugin written (off until /memory on)"
# <<< memory plugin

# ---------------------------------------------------------------------------
# 4. opencode.jsonc
# ---------------------------------------------------------------------------
step "4/5  Write OpenCode config"
CONFIG_DIR="$HOME/.config/opencode"
CONFIG="$CONFIG_DIR/opencode.jsonc"
mkdir -p "$CONFIG_DIR"

if [ -f "$CONFIG" ]; then
  BACKUP="${CONFIG}.bak-$(date +%Y%m%d-%H%M%S)"
  n=1
  while [ -e "$BACKUP" ]; do BACKUP="${CONFIG}.bak-$(date +%Y%m%d-%H%M%S)-$n"; n=$((n+1)); done
  cp -p "$CONFIG" "$BACKUP"
  # the config holds the key: its backups are private too, and only the newest five are kept
  # (audit I4: every run added a world-readable copy)
  chmod 600 "$BACKUP" "$CONFIG" 2>/dev/null || true
  ls -1t "${CONFIG}".bak-* 2>/dev/null | tail -n +6 | while IFS= read -r old; do rm -f "$old"; done
  info "backed up existing config → $BACKUP"
fi

# Generate/merge the config in Python (handles JSONC comments + trailing commas).
# Discovers model IDs from the host at install time via /router/models (no auth).
MTPLX_INSTALL_KEY="$KEY" python3 - "$BASE" "" "$PLUGIN_DIR" "$CONFIG" "$FRESH" "$IMAGE_PLUGIN_DIR" "$SKIP_IMG" "$MEMORY_PLUGIN_DIR" <<'MTPLX_CFG'
import json, os, sys, urllib.request, urllib.error, subprocess

def http_get(url, headers=None, timeout=15):
    """GET url, return body bytes. python.org builds of Python on macOS ship no CA
    bundle, so urllib fails with CERTIFICATE_VERIFY_FAILED on the host's Tailscale
    certificate. curl uses the system keychain, so fall back to it."""
    try:
        req = urllib.request.Request(url, headers=headers or {})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.read()
    except Exception as exc:
        if "CERTIFICATE_VERIFY_FAILED" not in str(exc):
            raise
        # headers (the key) on stdin, not in the command line other users can see in ps (review Q25)
        cmd = ["curl", "-fsS", "-m", str(timeout)] + (["-H", "@-"] if headers else []) + [url]
        hdrs = "".join(f"{k}: {v}\n" for k, v in (headers or {}).items()).encode()
        return subprocess.run(cmd, check=True, capture_output=True, input=hdrs).stdout

base, key, plugin_path, cfg_path, fresh_s, image_plugin_path, skip_img = sys.argv[1:8]
memory_plugin_path = sys.argv[8] if len(sys.argv) > 8 else ""
key = os.environ.get("MTPLX_INSTALL_KEY") or key       # from the environment, not argv (I6)
fresh = fresh_s == "1"   # argv strings are truthy in Python; parse explicitly
base = base.rstrip("/")

# ---------------------------------------------------------------------------
# Discover model IDs from the host (public endpoint, no auth required).
# ---------------------------------------------------------------------------
def fetch_models():
    url = f"{base}/router/models"
    try:
        return json.loads(http_get(url))
    except Exception as exc:
        print(f"ERROR: cannot reach {url}: {exc}", file=sys.stderr)
        print("The host is not reachable — model IDs cannot be discovered.", file=sys.stderr)
        print("Make sure the host is online and the Tailscale URL is correct.", file=sys.stderr)
        sys.exit(1)

models_resp = fetch_models()
model_map = {p["prefix"]: p for p in models_resp["providers"]}

# ---------------------------------------------------------------------------
# Strip // and /* */ comments (string-aware) and trailing commas (string-aware).
# ---------------------------------------------------------------------------
def _no_comments(text):
    out, i, n = [], 0, len(text)
    in_str = esc = False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        out.append(c)
        i += 1
    return "".join(out)


def _no_trailing_commas(text):
    out, i, n = [], 0, len(text)
    in_str = esc = False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
            continue
        if c == ",":
            j = i + 1
            while j < n and text[j] in " \t\r\n":
                j += 1
            if j < n and text[j] in "}]":
                i += 1
                continue
        out.append(c)
        i += 1
    return "".join(out)


def strip_jsonc(text):
    """JSONC to JSON: comments first, then trailing commas, both string-aware, and a UTF-8 BOM
    dropped. Doing commas in the same pass kept a comma that a comment followed, so a valid
    config failed to parse and was rewritten from nothing (audit 2026-12-11, I2)."""
    return _no_trailing_commas(_no_comments(text.lstrip("\ufeff")))

def load():
    """The existing config, or None if there is none. One that cannot be read stops the
    installer with nothing changed: merging into {} wiped the person's other providers and
    settings (audit I2). UTF-8 always: Windows' own code page failed on any non-ASCII text (I3)."""
    if not os.path.exists(cfg_path):
        return None
    try:
        with open(cfg_path, encoding="utf-8-sig") as f:
            return json.loads(strip_jsonc(f.read()))
    except Exception as e:
        print("Could not read your OpenCode config %s (%s). Nothing was changed: fix it, or run "
              "the installer again with %s (your config is kept as a backup)." % (cfg_path, e, "--fresh"),
              file=sys.stderr)
        sys.exit(3)

# Build provs from discovered model IDs.
provs = {}
for prefix, name, mid_key, display_key in [
    ("mtplx-inkling",   "MTPLX (Inkling 2 Mini)",            "id",  "Inkling-2-Mini-MTPLX-Optimized-Quality"),
    ("mtplx-qwen4ou8",  "MTPLX (Qwen4 35B-A3B OpenUncensored 8-bit)","id",  "Qwen4-35B-A3B-Uncensored-oQ8e-mtp"),
    ("mtplx-qwen48",    "MTPLX (Qwen4 35B-A3B 8-bit)","id",  "Qwen4-35B-A3B-oQ8e-mtp"),
    ("mtplx-gemma4u",   "MTPLX (Gemma 4 26B-A4B Uncensored)","id",  "gemma-4-26B-A4B-it-ultra-uncensored-heretic"),
    ("mtplx-gemma4",    "MTPLX (Gemma 4 31B)",              "id",  "gemma-4-31B-it"),
]:
    p = model_map.get(prefix)
    if p is None:
        continue  # host hasn't published this model yet
    provs[prefix] = (name, p[mid_key], display_key)

# Only offer the models this key may actually use. The router's /v1/models answers
# with exactly those (admin sees all; deprecated and restricted models are hidden
# from keys without the class). If the question fails (older host, network), keep
# every published model rather than writing an empty config.
def allowed_ids():
    try:
        data = json.loads(http_get(f"{base}/v1/models", {"Authorization": f"Bearer {key}"})).get("data") or []
        return {m.get("id") for m in data if m.get("id")} or None
    except Exception:
        return None

_allowed = allowed_ids()
if _allowed is not None:
    _only = {pid: v for pid, v in provs.items() if v[1] in _allowed}
    if _only:
        provs = _only

# Context window per provider, matching the host's CONTEXT_WINDOW in
# model-config/*.conf (sized from the 2026-12-02 memory/quality benchmark).
CONTEXT = {
    "mtplx-inkling": 196608,
    "mtplx-qwen4ou8": 458752,
    "mtplx-qwen48": 458752,
    "mtplx-gemma4u": 262144,
    "mtplx-gemma4": 98304,
}

# Providers of models removed from the host. Not offered any more; listed so that
# --update deletes them from an old config (see the clean-up loop below).
RETIRED_PROVIDERS = set(["mtplx", "mtplx-27b", "mtplx-35b", "mtplx-flashnext", "mtplx-sushi", "mtplx-qwen4u", "mtplx-qwen35u",
                         "mtplx-qwen4", "mtplx-qwen4ou"])   # the 6-bit Qwen4 packs, retired 2026-12-14

# Models that read text only (no vision tower): OpenCode must not send them images.
TEXT_ONLY = set()

def provider(pid, name, mid, display):
    return {
        "name": name,
        "package": "@opencode/ai/providers/openai-compatible",
        "settings": {
            "baseURL": f"{base}/{pid}/v1",
            "apiKey": key,
            "timeout": False,
            "chunkTimeout": 900000,
        },
        "headers": {"x-mtplx-client": "opencode"},
        "models": {
            mid: {
                "name": display,
                "compatibility": {"reasoningField": "reasoning_content"},
                "capabilities": {
                    "tools": True,
                    "input": ["text"] if pid in TEXT_ONLY else ["text", "image"],
                    "output": ["text"],
                    "reasoning": {"supported": True},
                },
                "limit": {"context": CONTEXT.get(pid, 65536), "output": 16384},
            }
        },
    }

cfg = {} if fresh else (load() or {})
providers = cfg.get("providers", {})
for pid, (name, mid, display) in provs.items():
    providers[pid] = provider(pid, name, mid, display)
# Drop MTPLX providers this key can no longer use, or whose model was removed (an
# earlier install may have written them); anything that is not one of ours is left alone.
for pid in [p for p in providers if (p in CONTEXT or p in RETIRED_PROVIDERS) and p not in provs]:
    del providers[pid]
cfg["providers"] = providers

cfg.setdefault("$schema", "https://opencode.ai/config.json")
# Default model: Qwen4 35B-A3B 8-bit (unrestricted: every key; owner, 2026-12-14: "make
# qwen48 default"), else the first model the key may use.
# Subagents use the same model as the main agent, so they share the loaded weights
# instead of loading a second model.
PREFERRED = ["mtplx-qwen48", "mtplx-qwen4ou8", "mtplx-gemma4u", "mtplx-gemma4", "mtplx-inkling"]   # qwen48 is the default (2026-12-14)
_default = next((p for p in PREFERRED if p in provs), None) or next(iter(provs), None)
# Only our own defaults: a default model, agents or compaction the person set for another
# provider are left alone (audit I8; this used to replace them on every run).
def _ours(v):
    return not v or str(v).startswith("mtplx")
if _default and _ours(cfg.get("model")):
    cfg["model"] = f"{_default}/{provs[_default][1]}"
_sub = _default
cfg.setdefault("compaction", {"auto": True, "buffer": "25%"})
if _sub:
    _sub_model = f"{_sub}/{provs[_sub][1]}"
    agents = cfg.get("agents") if isinstance(cfg.get("agents"), dict) else {}
    for _name in ("general", "explore"):
        _cur = agents.get(_name)
        if not isinstance(_cur, dict) or _ours(_cur.get("model")):
            # only the model is ours: the person's own settings for the agent stay (review Q22)
            _new = dict(_cur) if isinstance(_cur, dict) else {}
            _new.setdefault("mode", "subagent")
            _new["model"] = _sub_model
            agents[_name] = _new
    cfg["agents"] = agents
plugins = cfg.get("plugins", [])
if plugin_path not in plugins:
    plugins.append(plugin_path)
# Only list the image plugin when it was actually installed (or kept from
# an earlier run with it present on disk).
if skip_img == "0" or os.path.isdir(image_plugin_path):
    if image_plugin_path not in plugins:
        plugins.append(image_plugin_path)
else:
    plugins = [p for p in plugins if p != image_plugin_path]
# The memory plugin is listed once installed; it stays idle until /memory on.
if memory_plugin_path and os.path.isdir(memory_plugin_path) and memory_plugin_path not in plugins:
    plugins.append(memory_plugin_path)
cfg["plugins"] = plugins

# ComfyUI MCP: S.'s agent kit, served by the HOST over streamable HTTP (the
# kit server itself is stdio-only and pins ComfyUI to loopback, so it cannot
# run on this machine). Write/refresh ONLY our own server entry — the user's
# other MCP servers survive the merge.
mcp_cfg = cfg.get("mcp") if isinstance(cfg.get("mcp"), dict) else {}
servers = mcp_cfg.get("servers") if isinstance(mcp_cfg.get("servers"), dict) else {}
servers["comfyui"] = {
    "type": "remote",
    "url": f"{base}/comfy/mcp",
    "oauth": False,
    # The host requires your key: results and prompts are per-user and sealed.
    "headers": {"Authorization": f"Bearer {key}"},
    "protocol": "legacy",
    "timeout": {"startup": 60000, "catalog": 60000, "execution": 600000},
}
# Studio: the host's MLX media tools (speech, sound, music, text in images, video), served the
# same way; files go in and out with the plugin's studio_upload / studio_download.
servers["studio"] = {
    "type": "remote",
    "url": f"{base}/studio/mcp",
    "oauth": False,
    "headers": {"Authorization": f"Bearer {key}"},
    "protocol": "legacy",
    "timeout": {"startup": 60000, "catalog": 60000, "execution": 600000},
}
mcp_cfg["servers"] = servers
cfg["mcp"] = mcp_cfg

# private (it holds the key) and whole: a temp file renamed into place (audit I3, I4)
_tmp = cfg_path + ".tmp"
_fd = os.open(_tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(_fd, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
os.replace(_tmp, cfg_path)
try:
    os.chmod(cfg_path, 0o600)
except OSError:
    pass
print(f"wrote {cfg_path}")
MTPLX_CFG

ok "config written to $CONFIG"
if [ "$FRESH" = "1" ]; then
  info "mode: --fresh (MTPLX-only config; other providers, if any, are in the backup)."
else
  info "mode: merge (your other providers, if any, were preserved)."
fi

# ---------------------------------------------------------------------------
# 5. Tailscale login
# ---------------------------------------------------------------------------
if [ "$SKIP_TS" = "1" ]; then
  step "Tailscale login (skipped)"
  info "--skip-tailscale set; the host is reachable without it."
else
step "5/5  Log in to Tailscale"
if ! command -v tailscale >/dev/null 2>&1; then
  # The Tailscale cask may place the CLI in several locations.
  # Try them all, then fall back to a broad find.
  found_ts=0

  # 1. Homebrew bin (wrapper script or symlink)
  for candidate in /opt/homebrew/bin/tailscale /usr/local/bin/tailscale; do
    if [ -x "$candidate" ]; then
      export PATH="$(dirname "$candidate"):$PATH"
      found_ts=1
      break
    fi
  done

  # 2. Inside the app bundle (Apple Silicon cask layout)
  if [ "$found_ts" -eq 0 ]; then
    for candidate in \
      /opt/homebrew/Caskroom/tailscale/*/Tailscale.app/Contents/MacOS/tailscale \
      /usr/local/Caskroom/tailscale/*/Tailscale.app/Contents/MacOS/tailscale; do
      if [ -x "$candidate" ]; then
        export PATH="$(dirname "$candidate"):$PATH"
        found_ts=1
        break
      fi
    done
  fi

  # 3. The app's own binary (App Store or standalone app): it is the CLI when given arguments.
  #    It is "Tailscale" with a capital T, so a function rather than PATH (case-sensitive disks).
  #    (macOS's find has no -executable, which made this step end the script: audit I7.)
  if [ "$found_ts" -eq 0 ] && [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]; then
    tailscale() { /Applications/Tailscale.app/Contents/MacOS/Tailscale "$@"; }
    found_ts=1
  fi

  if [ "$found_ts" -eq 0 ]; then
    warn "tailscale CLI not found on PATH."
    info "Open the Tailscale app, then re-run this script — it is idempotent."
    exit 3      # not finished: never 0 (audit I14)
  fi
  ok "Found tailscale CLI (added to PATH)"
fi

ts_status() { tailscale status 2>&1 || true; }
# 0 = logged in, 1 = logged out, 2 = daemon unreachable
ts_state() {
  local out
  out="$(ts_status)"
  if printf '%s' "$out" | grep -qiE 'could not connect|no such file|connection refused'; then
    echo 2
  elif printf '%s' "$out" | grep -qi 'logged out'; then
    echo 1
  else
    echo 0
  fi
}

case "$(ts_state)" in
  1)  # logged out → run `tailscale up`, print the one-time URL, wait
    info "Starting 'tailscale up' — this prints a one-time login URL."
    TS_UP_LOG="$(mktemp -t mtplx-ts-up.XXXXXX)"
    if [ "$OS" = "Linux" ]; then
      # Only root may log Tailscale in on Linux. Ask for the password now, in the foreground
      # (a background sudo cannot ask); --operator lets this account run tailscale afterwards.
      info "Tailscale needs your password to log this computer in (sudo tailscale up)."
      sudo -v || { err "sudo was refused; log in yourself: sudo tailscale up --operator=$USER"; exit 3; }
      sudo -n tailscale up --operator="$USER" --hostname="$HOSTNAME" >"$TS_UP_LOG" 2>&1 &
    else
      tailscale up --hostname="$HOSTNAME" >"$TS_UP_LOG" 2>&1 &
    fi
    UP_PID=$!
    URL=""
    for _ in $(seq 1 30); do
      URL="$(grep -oE 'https://login\.tailscale\.com/[A-Za-z0-9/_-]+' "$TS_UP_LOG" | head -1 || true)"
      [ -n "$URL" ] && break
      kill -0 "$UP_PID" 2>/dev/null || break
      sleep 1
    done
    if [ -n "$URL" ]; then
      say ""
      say "  Open this URL in your browser and log in (one time):"
      say "      $URL"
      say "  (If it looks expired, re-run this script — it is idempotent.)"
      say ""
    else
      if [ "$OS" = "Linux" ]; then warn "No login URL appeared yet; see: tailscale status"
      else warn "No login URL appeared yet; check the Tailscale app in the menu bar."; fi
    fi
    info "Waiting for you to complete the login (up to ~10 minutes)…"
    logged=0
    for _ in $(seq 1 300); do
      [ "$(ts_state)" = "0" ] && { logged=1; break; }
      sleep 2
    done
    wait "$UP_PID" 2>/dev/null || true
    rm -f "$TS_UP_LOG"
    if [ "$logged" = "1" ]; then
      ok "Tailscale is logged in. This machine is on the tailnet."
      tailscale status | sed 's/^/    /' || true
    else
      warn "Not logged in yet. Complete the login, then re-run this script"
      warn "(everything else is already installed, so it will just verify)."
      exit 3      # not finished (audit I14: this used to exit 0)
    fi
    ;;
  2)
    warn "The Tailscale daemon is not reachable yet."
    if [ "$OS" = "Linux" ]; then warn "Start it (sudo systemctl enable --now tailscaled), then re-run."
    else warn "Open the Tailscale app (menu-bar icon), give it a moment, then re-run."; fi
    exit 3
    ;;
  *)
    ok "Tailscale is already logged in."
    ;;
esac
fi

# ---------------------------------------------------------------------------
# 6. Verify
# ---------------------------------------------------------------------------
VERIFY_FAIL=0
if [ "$NO_VERIFY" = "1" ]; then
  step "Verify (skipped)"
  info "--no-verify set."
else
  step "Verify the connection"
  say "  GET $BASE/health"
  if health="$(curl -fsS -m 15 "$BASE/health" 2>&1)"; then
    ok "router reachable: $health"
  else
    VERIFY_FAIL=1
    err "could not reach the router at $BASE/health"
    err "  → is the host's Mac on? did it run 'tailscale serve --bg http://127.0.0.1:8100'?"
    err "  → is this machine in the same tailnet?"
  fi

  say "  GET $BASE/v1/models   (with your key)"
  # the header from stdin (printf is a shell builtin): never on curl's command line (I6)
  if models="$(printf 'Authorization: Bearer %s\n' "$KEY" | curl -fsS -m 20 -H @- "$BASE/v1/models" 2>&1)"; then
    ok "key accepted — model list:"
    printf '%s' "$models" | python3 -c 'import sys,json
t=sys.stdin.read()
try:
    for m in json.loads(t).get("data",[]): print("    - "+m.get("id","?"))
except Exception: print("    "+t[:200])' || true     # a non-JSON answer used to end the script (audit I11)
  else
    VERIFY_FAIL=1
    err "the router rejected the key (or the host is down)."
    err "  → check the key; the host revokes with './mtplx-router.sh key rm <name>'."
  fi

  say "  GET $BASE/image/health   (host-side image job service)"
  if imghealth="$(curl -fsS -m 15 "$BASE/image/health" 2>&1)"; then
    ok "image service reachable: $imghealth"
  else
    warn "could not reach the image service at $BASE/image/health."
    warn "  → the host's mtplx-image service may not be running; generate_image"
    warn "    will report that until the host restarts it."
  fi

  say "  GET $BASE/video/health   (host-side video job service)"
  if vidhealth="$(curl -fsS -m 15 "$BASE/video/health" 2>&1)"; then
    ok "video service reachable: $vidhealth"
  else
    warn "could not reach the video service at $BASE/video/health."
    warn "  → the host's mtplx-video service may not be running; generate_video"
    warn "    will report that until the host restarts it."
  fi
fi

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
say ""
say "All done. Next:"
say "  1. Open a new terminal (so OpenCode is on PATH), then in any project:"
say "         opencode"
say "  2. It starts on Qwen4 35B-A3B 8-bit; switch with /models."
say "  3. You can also ask it to generate an image (generate_image, ~1 min) or"
say "     a 5-second clip (generate_video, ~2.5 h on the host — confirm before"
say "     firing one; the tool waits and saves the MP4 locally)."
say ""
info "Your API key and the host URL live in $CONFIG"
info "Re-run this script any time to re-verify or repair the setup."
if [ "${VERIFY_FAIL:-0}" = "1" ]; then
  err "Installed, but the check above failed: fix that, then re-run this script."
  exit 4      # installed but not working: not 0 (audit 2026-12-11, I14)
fi
