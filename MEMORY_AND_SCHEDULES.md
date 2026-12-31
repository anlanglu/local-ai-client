# Memory, schedules and your home base

The models can remember things about you, run tasks on a schedule, and keep your chats
the same on every device. All of it lives on **your** machines. The shared host only runs
the models: it never stores your memory, your chats or your schedules.

Everything here is off until you turn it on. If you never touch it, nothing changes.

## Pick a level

| Level | You need | Memory | Schedules | Chats |
|---|---|---|---|---|
| **None** (default) | nothing | none | none | each device keeps its own |
| **Laptop only** | the client installer (memory); `local-ai-homebase-install.sh --laptop` for schedules (Mac only) | files on your computer; the chat page keeps its own in the browser | run while your Mac is awake | each device keeps its own |
| **Home base** | one always-on Mac, Linux computer or Windows PC of yours, on your own Tailscale, set up with `local-ai-homebase-install.sh` (Mac, Linux) or `local-ai-homebase-install.ps1` (Windows) | on that computer | run at any hour | the same on every device |

Two separate installers:

- **The client installer** (`local-ai-client-install.sh` / `.ps1`) goes on every computer you
  use the host from. All it adds for memory is the OpenCode memory plugin, which does
  nothing until you type `/memory on`. It installs no server and no background jobs.
- **The home base installer** (`local-ai-homebase-install.sh` for a Mac or Linux,
  `local-ai-homebase-install.ps1` for Windows) goes on the one computer you want as your home base,
  and nowhere else.

Moving up keeps everything: when a browser connects to a home base, the chat page adds that
browser's memory to it (skipping lines it already has), and the files are the same format at
every level.

## Memory in OpenCode

1. In OpenCode, type `/memory on`, then restart OpenCode.
2. Tell it what to remember: "remember that I prefer short answers", or "remember for my
   garden project that tomatoes are in bed 2".

It also saves on its own when it learns something lasting: who you are, how you like
answers, or an ongoing project and its decisions, including things it finds with its tools.
Each time, it tells you in one line what it saved, so you can say "forget that". It doesn't
save one-off requests, and it never saves passwords or keys. A fact that is
already saved is never saved twice.

With memory on, the agent loads your short profile once at the start of each conversation
and looks up a project note only when the task is about that project. A conversation keeps
the memory it started with, so the host can keep reusing its prompt cache. Things saved
during a conversation apply from the next one.

Your memory is plain text you can edit:

| File | What it is |
|---|---|
| `~/.local_ai/memory/profile.md` | who you are, how you like answers (1,600 characters at most) |
| `~/.local_ai/memory/notes/<name>.md` | one note per project: `# Title`, a blank line, then short facts |

(On a home base shared with someone else, these files are sealed: edit memory in the chat page
instead. See "Sharing your home base".)

`/memory status` shows where it lives and how full it is. `/memory off` (then restart)
starts conversations without it; nothing is deleted. Memory never keeps passwords or keys.

With a home base, type `/memory home https://<your-home-base>.<your-tailnet>.ts.net` (then
restart) and OpenCode uses the memory there instead; `/memory home off` goes back to the
files on this computer. This works on Windows too.

## Memory on the chat page

Settings → **Memory**: tick "Use memory in new chats", or use the **Memory** button next to
the message box. There is nothing to fill in: memory is handled in the chat, the same way as
in OpenCode. The model saves what you ask it to remember and lasting facts it learns; each
save shows under its reply ("Saved to your profile: …") with **Undo**, and "forget that I'm
vegetarian" removes it, also with Undo. Settings shows how much is saved. Under the first
reply of a chat, "Used 2 memories" shows what it started with.

Without a home base, the chat page keeps memory only in that browser. Your other devices
don't see it, and it's lost if the browser's data for the site is cleared (Safari also clears
it after about 7 days without a visit). Settings says so. With a home base, every device
shares it.

## Schedules

With a home base, add schedules in the chat page: ask in a chat with **Tools** on ("every weekday
at 7, give me…"), or use Settings → Home base → Add a schedule. You can also use `local-ai-assist` on the home
base itself (on Windows, in PowerShell: `python ~\.local_ai\bin\local-ai-assist schedule list`).
Without one, on a Mac, run `local-ai-homebase-install.sh --laptop` first: it installs
`local-ai-assist` but starts no home base. On Windows and Linux, schedules need a home base. If a Mac
with laptop schedules later uses a home base (`local-ai-assist home use <address>`), its schedules
move to the home base and stop running on the Mac.

```sh
~/.local_ai/bin/local-ai-assist schedule add "weekdays 08:00" "Summarise this week's news about home batteries"
~/.local_ai/bin/local-ai-assist schedule list
~/.local_ai/bin/local-ai-assist schedule run <id>       # run it now
~/.local_ai/bin/local-ai-assist schedule results
~/.local_ai/bin/local-ai-assist schedule remove <id>
```

| When | Means |
|---|---|
| `daily 08:00`, `weekdays 7:30am`, `weekends 10:00` | that time on those days |
| `mon,thu 18:00` | those days only |
| `monthly 5 19:00`, `monthly` | day 5 of every month at 19:00; `monthly` alone is day 1 at midnight. Days 29 to 31 run on the last day of shorter months |
| `hourly`, `hourly :15` | every hour, on the hour or at :15 |
| `every 30m`, `every 2h` | every so often (15 minutes at least) |
| `weekdays 06:00-19:00 every 15m` | every 15 minutes inside a window: 06:00, 06:15, … 19:00 on weekdays. Also `mon,wed 9-5pm every 2h`, `weekdays every 15m from 6am to 7pm`, `daily 22:00-02:00 every 1h` (past midnight), `weekdays every 30m` (all day). A run missed while the home base was off happens once, and only while the window is still open |

Add `--tools` to let the task search the web and work with files (and use the MCP servers
you connected in the chat page's Settings for that model). Without it, the task is one
plain chat reply.

Scheduled tasks run in the host's background queue, so they never make a live chat wait.
Without a home base, launchd runs them while your Mac is awake (one missed while it slept
runs when it wakes), and macOS shows a notification when the result is ready. A home base
can notify your phone and other devices instead (see "Notifications when a schedule
finishes" below).

### Apple Health from a phone

The iOS app sends each day's Apple Health numbers (steps, energy, exercise, sleep, heart, weight,
food, workouts) to the home base with `POST /api/health/snapshots`: the finished day after midnight,
today's when the app opens, when Apple Health has something new, and before an Everything request, and
once a day the last month at once (`{"snapshots": [...]}`), for what arrived in Health late. **Upload
Health Data Now** in Settings → Health → Where It Goes does it by hand. A day's other numbers are under
`more`, by name (`sleep_h`, `resting_bpm`, `protein_g`...).

**Logging to Apple Health.** With Tools on, the agent in a chat about health has tools to log meals, water
and weights, to correct them and to take them out (the host's `local_ai_health.py`). Only the iPhone can
write to Apple Health, so what it logs is kept here (`health/log.json`) and the iPhone is woken to fetch
and write it; without a push it does so the next time it is opened. That works for chats in the app and on
the chat page, requests through Everything and schedules alike. For the devices:

    GET  /api/health/log?since=<rev>   {rev, write, entries: [{date, name, time, what, values, kg, at, gone, state, why, rev}]}
    POST /api/health/log               {ops: [{op: "log" | "remove", date, name, ..., at}], chat, msg}
    POST /api/health/log/done          {id, label, can, items: [{date, name, at, state: "done" | "held" | "failed", why}]}
    POST /api/health/agent             {title, health, text} -> {health: what an agent task gets, or null}

An entry is known by its day and name, and `at` (milliseconds) says which of two is the later, so sending
the same thing twice changes nothing. A past day that already has food from another app is held back on the
iPhone (`state: "held"`) until the person chooses: `over: "override"` makes the day come to these amounts (iOS
lets no app delete another's entries, so only the difference is added), `over: "add"` adds them on top. `write` says whether an iPhone has said it may write (`can`); when
none has, the agent is told it can only read.

The home base keeps about a month of snapshots for each person, one a day, and gives the newest
to the chosen schedules and health-related chat/Everything requests as labelled context; the
others never see it. You choose which in the app
(Settings, Health, Where It Goes, or on the schedule's own page). Until you do, a schedule follows
the chat its results go to, if you chose there (Use Health Data, in the menu under a chat's title),
and else gets it when it is about health: a chat named "health", "fitness", "meals" and the like,
or a task that says "Apple Health", "my health", "calories", "workouts", "my steps" or "my weight".
Other devices set it with `PUT /api/schedules/<id>` `{"health": true | false | null}` (`null`: not
chosen); the list says what it comes to in `health_on`.

It is a stored snapshot, not a live HealthKit reading. A current-day upload is partial until the
next daily upload; its upload time and that fact are included in the context. If the phone is offline
or iOS defers background work, the app catches up on its next launch or foreground; until then the
schedule or request uses the newest snapshot it already has.
HealthKit unavailable, unauthorized and error states are uploaded explicitly rather than
being presented as a day of zero measurements.

With two devices on one key, the upload with the most in it counts for each day, so an iPad that
may not read Health doesn't replace what the phone sent. When the newest day has no measurements
at all, schedules get the last day that has, with its date, and are told why the newer one is empty.

## Home base (an always-on Mac, Linux computer or Windows PC)

You need one computer that stays on, logged in to Tailscale on your own tailnet. Your other
devices must be on that tailnet too, unless you make the home base public (below). OpenCode
doesn't have to be installed on it.

1. Download `local-ai-homebase-install.sh` (from the same release as the client installer)
   and run it on that Mac (Linux and Windows: see their sections below):
   ```sh
   chmod +x local-ai-homebase-install.sh
   ./local-ai-homebase-install.sh
   ```
   It:
   - asks for your key once, unless the client installer already ran on this Mac;
   - installs `~/.local_ai/bin/local-ai-assist` and starts the home base, which listens on
     127.0.0.1 only;
   - offers to run `tailscale serve`, which makes the home base reachable from your own
     tailnet only. It never changes a serve setup that is already there;
   - asks whether to put it on the internet too (default no; see below);
   - checks the power settings below, and prints your home base's address,
     `https://<this-mac>.<your-tailnet>.ts.net`.
2. If the installer flagged them, change these settings in System Settings → Energy:
   turn on "Prevent automatic sleeping when the display is off" and "Start up automatically
   after a power failure". The home base runs in your user account, so after a restart it
   starts only once you log in. With FileVault on, the Mac waits at the password screen
   until then.
3. Use it from your devices:
   - the chat page: Settings → **Home base** → paste the address → Connect;
   - OpenCode on your other computers: `/memory home <address>`, then `/memory on`, and
     restart OpenCode;
   - OpenCode on the home base Mac itself: just `/memory on`. It reads the same files.

Re-run the installer any time to update `local-ai-assist`; your data stays.

### A Linux computer as your home base

The Mac installer, `local-ai-homebase-install.sh`, also runs on Linux with systemd (tested on
Ubuntu 26.04 LTS). Run it in a terminal the same way; it takes the same options except
`--laptop`. What is different on Linux:

- **Python.** It uses the system's `/usr/bin/python3` (3.9 or later). For notifications and
  sharing it uses the system's own `cryptography` package when there is one (Ubuntu ships
  `python3-cryptography`); otherwise it tries pip, and if that is missing too it says which
  package to install.
- **Starting it.** A systemd user service, `local-ai-homebase`, keeps it running
  (`systemctl --user status local-ai-homebase`). Its log is `~/.local_ai/logs/homebase.log`.
- **After a restart** it starts before anyone logs in, if systemd's "linger" is on for your
  account. The installer turns it on, which may ask for your password
  (`sudo loginctl enable-linger $USER`); without it, the home base starts once you log in.
- **Tailscale.** On Linux only root may change `tailscale serve` until your account is
  Tailscale's operator. The installer offers `sudo tailscale set --operator=$USER` when
  that is needed (the client installer sets it when it logs Tailscale in).
- **Power.** It checks GNOME's setting for sleeping when plugged in (Settings → Power →
  Automatic Suspend). On a laptop, closing the lid suspends it even when plugged in; the
  installer checks that too and prints the fix: a file
  `/etc/systemd/logind.conf.d/10-lid-on-power.conf` with `[Login]` and
  `HandleLidSwitchExternalPower=ignore`, then `sudo systemctl kill -s HUP systemd-logind`
  (logind rereads it; no restart, no logout). On battery it still suspends. Starting again
  after a power cut is a BIOS/UEFI setting.
- **Privacy.** `~/.local_ai` is limited to your account. Linux can encrypt the disk (LUKS) only
  when it is installed; the installer says whether yours is.
- **No downloads needed.** A fresh Ubuntu has no `curl`; the installer doesn't need it.
- **Schedules only in the home base.** There is no `--laptop` level on Linux.
- **The browser** for the agent works when Node.js and Google Chrome are installed (not yet
  tried on Linux).

### A Windows PC as your home base

The same home base runs on Windows 10 or 11. Download `local-ai-homebase-install.ps1` from the
same release, open PowerShell (no need for "Run as administrator") and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\local-ai-homebase-install.ps1
```

It asks the same questions as the Mac version, and takes `-Public`, `-Private`, `-NoServe`,
`-Yes`, `-Port N` and `-Uninstall`. What is different on Windows:

- **Python.** Windows has no Python of its own, so the installer installs Python 3.12 for
  your account (with winget, or from python.org) if it finds no Python 3.9 or later.
- **Starting it.** A Task Scheduler task in your account, "Local AI home base", starts it when
  you log in and keeps it running, with no window. If a work or school policy forbids
  new tasks, it uses your Startup folder instead.
- **After a restart** it starts once you log in, as on a Mac. Windows Update restarts PCs on
  its own: Settings → Accounts → Sign-in options → "Use my sign-in info to automatically
  finish setting up after an update" logs you in after those.
- **Power.** The installer checks that the PC never sleeps while plugged in; if it does,
  set Settings → System → Power → Screen and sleep → "When plugged in, put my device to
  sleep after" to Never, or run `powercfg /change standby-timeout-ac 0`. To start again
  after a power cut, look for "Restore on AC power loss" in the PC's BIOS/UEFI settings.
- **Privacy.** `%USERPROFILE%\.local_ai` is limited to your account. Turn on Device encryption
  or BitLocker, the Windows version of FileVault; the installer says whether it is on.
- **Its log** is `%USERPROFILE%\.local_ai\logs\homebase.log`.
- **Schedules only in the home base.** There is no `--laptop` level on Windows.

### Without Tailscale on your phone (public home base)

`./local-ai-homebase-install.sh --public` (Windows: `-Public`) also puts the home base on the internet (Tailscale
Funnel), at the same address, so your phone and other devices reach it without Tailscale.
`--private` makes it tailnet-only again. What protects it then:

- It opens only with a code made from your key. That code is not the hash of your key the
  shared host stores, so even someone who could read the host's key list can't open it.
- 10 wrong keys from one device in 10 minutes lock that device out for 15 minutes.
- The connection is encrypted all the way to your home base; Tailscale can't read it.

The risk: anyone who gets your key (for example from a browser where you ticked "Remember
me") can read your memory and chats. On your tailnet only, they would also need one of your
devices. If your key leaks, ask the host admin for a new one and run the installer again.

With a home base, your memory, chat history and schedules live on it. Schedules run there
at any hour, and each result shows up in the chat page. You can add schedules
from the chat page too: ask for one in a chat with Tools on, or use Settings → Home base.

### Where results go

Each schedule sends its results either to **a new chat each time** (named after the schedule)
or to **one chat you pick**, such as your "Day trading" chat for daily option ideas. There, each
run adds a folded "⏰ Daily option ideas · scheduled run" message with the task, followed by
the result, so you can ask about it right there. The model sees those messages too, and knows
the schedule ran them rather than you.

- To change it: Settings → **Home base**, then **Results go to** under the schedule. The list
  shows your pinned chats first, then recent ones.
- A schedule you ask for in a chat sends its results to that chat, unless you ask for each
  result in a chat of its own.
- A schedule that doesn't name a model runs on the model of the chat its results go to, else
  on your default model (Settings → Chat). To give it a model of its own, or take it away: Settings →
  **Home base**, then **Model** under the schedule ("Same as Its Chat" or "Default Model" is no model of
  its own).
- If you delete that chat, the next result makes a new chat, and the schedule goes back to
  "a new chat each time".
- If you are typing in that chat when a result arrives, nothing is lost: the result appears
  after your messages.
- A run with Tools starts with the files that chat's latest agent reply left, such as a log it
  keeps. That includes a reply your phone started that finished while the phone slept, and a
  run waits up to 10 minutes for a reply still working there. A result shows only the files the
  run made or changed, not the ones it started with.
- A run with Tools may work for 30 minutes. Time it waits in line on the host (for its model to
  get its turn or load, or for a ComfyUI picture to start) isn't in that, up to 2 hours of it.
- A home base installed with version 2026-12-10-1010 or older needs the installer run
  again for this. Until then, every result is a new chat and Settings shows no picker.

### How hard it thinks

Each model has its own levels (Mistral: Low, High, Max). A schedule uses its chat's level, else your default
(Settings → Chat → Default Thinking Effort), else the one recommended for its model. To give it its own:
Settings → Home Base → Schedules → **Effort** (in the iPhone app: the schedule's **⋯** menu), or
`schedule add … --effort low`.

- **Low** is quick, and fine for look-ups and simple check-ins ("is lunch logged yet?").
- **High or Max** when it acts for you or a close call matters, such as trading. In our tests with Mistral, Low
  sold a made-up position it should have kept in 9 of 20 close calls; High in none of 20, Max in one of 20.

### Quiet checks: only tell me when something happens

A check that runs often (every 15 minutes, say) would add a result to its chat at every run. Make
it a **quiet check** instead, and a run that finds nothing stays out of the chat:

- Each run is told: if nothing needs your attention and it did nothing for you, answer with one
  line, `NOTHING TO REPORT:` and what it checked. Such a run adds no message and sends no
  notification. The home base only records when it checked and that line.
- A run that found something you asked to hear about, or did something (an order, a booking, a
  message), is posted to the chat and notifies you, as any schedule does. So is any other answer:
  when in doubt it posts.
- Nothing about those runs appears in the chat. Instead the chat it posts to gets a **Checks**
  button next to Tools, Memory and Browser, with the number of checks since your last message (a
  posted result or a message from you starts the count again). Tap it for every run, newest first:
  when it ran and how it went, and, tapped open, what it checked, how long it took, the model and
  its tool calls. **Check Now** there runs it at once. The home base keeps each check's runs for a
  week (500 at most).
- If a run fails, the failure is posted once. The same failure at the next runs is only recorded,
  until a run works again.
- Turn it on with **Only Post When It Finds Something**, in the add form or under any schedule in
  Settings. In a chat with Tools on, ask for "check … every 15 minutes and only tell me if …": the
  model suggests it as a quiet check ("only posted when it finds something"). From a terminal:
  `local-ai-assist schedule add "every 15m" "…" --tools --quiet`.
- Files carry on even though a quiet run isn't in the chat. Whatever starts work in that chat (your
  next message with Tools, another schedule there such as a daily summary, an Everything request
  filed there, and the check itself) starts from the chat's newest agent reply, with the newest
  quiet run's files over it when that run finished later. So a log the check keeps is complete
  for a summary that reads it and for you. Only its newest quiet run is kept, both here and on the
  host; a failed run keeps the one before.
- Every run is still a request to the host's models, in the background queue: a check every 15
  minutes is 96 a day.
- Needs home base version 2026-12-19-1300 or newer (2026-12-19-1400 for the files of quiet runs
  to reach the chat's other schedules and Everything). With an older one Settings shows no
  switch, and the chat page refuses a quiet suggestion rather than add an ordinary schedule that
  would post every run.
- A chat page left open keeps the code it loaded. Since 2026-12-19 it checks for a newer version
  when you come back to it: it reloads by itself into the same chat when nothing would be lost,
  else a bar above the message field offers Reload (anything typed is kept). A page opened before
  then has no such check: reload it once.

### Asking for a schedule in a chat

Turn on **Tools** (the button under the message box), then ask in your own words: "every weekday
half an hour after the market opens, give me option ideas", "check in on my breakfast, lunch and
dinner", "stop the daily option ideas", "move it to 6:45". The model suggests each schedule under
its reply, with the task each run will do:

    ⏰ Schedule "Lunch check-in": daily 13:23, with tools · results come to this chat
       Ask what I had for lunch and add it to my health log.
       [Add]  [Skip]

Nothing is set up until you press **Add**; the line then says when it runs next, with Undo. A
reply can suggest up to five. If there is no such line, nothing was scheduled, whatever the reply
says. It asks first because the agent reads web pages, and a page could try to talk it into adding
a schedule. Times are in the home base's time zone, and the model converts the times you give.
A schedule with the same name as one you have replaces it. There are no one-time runs ("tomorrow
at 3pm"): schedules repeat. Results come to the chat you asked in; say so if you want each one in
a new chat. Each run sees your saved profile and the notes its task is about, but not the chat's
earlier messages.

With Tools off the model can't schedule: it tells you to turn Tools on. Without a home base it
tells you it can't schedule anything, instead of pretending.

### Notifications

A home base can notify your phone or computer, even with the chat page closed, when:
- a schedule has run;
- a chat reply, agent task, Everything answer or an OpenCode session you wrote to from the page
  finishes while you're away (home base version 2026-12-29-0100 or later). If you still have it
  on the screen, nothing is sent; if you stopped it, neither;
- an OpenCode session needs your answer, or the browser needs your OK;
- a friend writes to you.

Tap the notification to open the result. Chat and agent links name the exact message, so a newer
reply in the same chat does not hide it.

1. **iPhone or iPad only:** open the chat page in Safari, tap Share → **Add to Home Screen**,
   then open the chat from that new icon. Apple allows notifications only there. That copy
   has its own storage, so sign in and connect your home base again in it.
2. In the chat page: Settings → **Home base** → turn on **Notifications**, and allow them when the
   browser asks.
3. **Send a test notification** checks it.

Do this on each device you want notified. Settings lists the other devices that get them, with
a button to remove each one. Signing out turns them off on that device.

What a notification shows: the name of the schedule, chat or friend, and what happened ("⏰ Card
statements · Done. Tap to read the result."), never the result or the message itself. Browser
notifications go through your browser's push service (Apple, Google or Mozilla). The home base
encrypts them for your device, so that service can't read them.

The native iOS app uses APNs instead. A paid Apple Developer account is needed for APNs; the
free-account app still works with foreground updates, the daily Health upload and Web Push.
Create an APNs key (`.p8`) with push notifications capability, then run on the home base:

```sh
~/.local_ai/bin/local-ai-assist home apns set TEAM_ID KEY_ID /path/AuthKey_KEYID.p8
~/.local_ai/bin/local-ai-assist home apns status
```

The command saves the provider in the same per-person, sealed `push.json` as browser devices;
the private key is never returned by the API. Production is the default; add `--sandbox` for
a sandbox provisioning profile. The installer also adds the optional `httpx[http2]` package
that APNs needs. If that download fails, APNs stays off and the existing notification and
Health paths continue to work.

The home base installer adds what browser notifications need: Python's `cryptography` package,
from PyPI, in `~/.local_ai/pylib`. A home base set up before 2026-12-10 needs the installer run
again. If the download fails, notifications stay off; everything else works.

**The iPhone app** gets the same notifications, through Apple's own service for apps. That takes a
signing key of the app's developer team, which only a paid Apple Developer membership can make:
1. On developer.apple.com, go to Certificates, Identifiers & Profiles → **Keys** → **+**. Name it, tick
   **Apple Push Notifications service (APNs)**, choose **Configure**: environment **Sandbox** for an app that
   Xcode puts on the phone (**Production** for TestFlight and the App Store), type **Team Scoped**.
   Download the `AuthKey_….p8` file. Apple gives it out only once.
2. On the home base: `~/.local_ai/bin/local-ai-assist push key ~/Downloads/AuthKey_XXXXXXXXXX.p8 --team TEAMID`
   (the Team ID is under Membership details). It asks Apple whether the key works, then keeps it in
   `~/.local_ai/apns.json`, readable by your account only. Everyone who shares the home base gets
   notifications with it. `push` lists the devices, `push key off` removes the key.
3. Open the app: it asks once whether it may send notifications. Settings → **Notifications** has the switch
   and a test.

Apple passes these on and could read them, so the home base encrypts them for the app too: Apple sees
that this app got something, and the line "Something new for you."

Live chats never pass through the home base: they go straight to the shared host and
stream word by word, as before. A reply being written on your laptop can be followed live
on your phone. If the home base is off, chats still work; memory and syncing pause until
it is back.

**What your phone and browsers keep** (home base version 2026-12-26-1500 or later). Your chats live
on the home base; a phone or a browser keeps the last two days of them, so it opens at once and
stays quick:
- Older messages: tap **Show Earlier Messages** at the top of a chat. A chat you haven't used for
  two days is kept by name and comes back when you open it.
- Pictures go from the device once the home base has them, and come back when you look at them.
- Nothing goes from a device before the home base has it. A message or picture sent while the home
  base is out of reach stays there until it has been saved.
- When the home base can't be reached, you can read the last two days and keep chatting. The model
  then gets the chat's summary and what is on the device, and the reply says so.
- So the home base holds the only full copy: back it up (on a Mac, Time Machine includes
  `~/.local_ai`). If you disconnect a device, it has only those two days.

With an older home base, or none, each device keeps everything, as before. A browser without
room for that ("Storage was full: pictures in older chats were removed from this browser.")
gets its pictures back from a home base; without one they are gone from that browser.

To remove it: `./local-ai-homebase-install.sh --uninstall` (Windows: `-Uninstall`). This:
- stops the home base and its schedule jobs (on Windows, its Task Scheduler task);
- removes `local-ai-assist`, `~/.local_ai/pylib` and the copy of your key;
- turns off the `tailscale serve` setting it added (and Funnel, if it was on).

Your memory, chats and schedules stay in `~/.local_ai`.

## A browser for the agent (bookings)

A home base on a Mac can also run a web browser that the agent (Tools on, in the chat page) uses
for you: to find a restaurant table and book it, look up hotel rooms, and the like. It is Google
Chrome on the home base, with a profile of its own, separate from your own Chrome. The home base
installer sets it up when Node.js and Google Chrome are installed there (`brew install node`; skip
it with `--no-browser`). It stays off until you turn it on.

1. Chat page → Settings → **Home base** → **Browser** → tick "Let the agent use the browser on my
   home base". This also adds it to Tools, as "Home browser".
2. Sign in to the sites you use, once: pick one under "Sign in to a site" and press **Open on home
   base**, then **Take over** (below) and sign in from the chat page, even on your phone. You can
   also sign in on the home base's own screen. The browser stays signed in.
3. In a chat with Tools on, ask: "Find a table for 2 this Friday around 7 near Hayes Valley on
   OpenTable, and book the best one."

### Watch it, or take over

The **Browser** button next to Tools (or **See the page** on the approval bar, or **Watch or take
over** in Settings) shows the browser's page in the chat page, about once a second. Watching
changes nothing: the agent keeps working.

Press **Take over** to use the page yourself: tap the picture to click there, type in the box under
it (tap the field on the page first; **Hide what I type** masks it for passwords, **Press Enter
after** sends a form), and use ‹, the address box, ▲ ▼ and the Tab ⌫ ⏎ keys. **Zoom** makes a
desktop page easier to read on a phone. A link that opens a new tab switches to it, and the tabs
show above the address. While you have control, the agent is told to wait, so you don't have to
press Stop. **Hand back to the agent** (or closing the panel) gives it back and leaves "carry on"
ready in the message box; send it and the agent looks at the page as you left it. The takeover
also ends by itself about 90 seconds after the panel stops asking (your phone locked). If you leave
the page on a site that isn't on the list, the agent's next step is pulled back from it.

What you type goes from the chat page straight to your home base and into the page, never through
the shared host, and the home base keeps no copy of it. The picture is a still image updated about
once a second, so it suits forms, sign-ins and picking a time, not video or dragging.

What it will and won't do:

- **It asks before booking.** Before any click that books, pays or cancels ("Complete
  reservation", "Pay", "Book now", "Cancel reservation"…, or OK on the page's own "Cancel your
  reservation?" box), the home base stops it. The agent tells
  you what it would book (place, date and time, party size, price, deposit, cancellation terms), a
  bar above the message box asks **Approve and continue** or **Decline**, and your devices with
  notifications on get one. An approval allows that one click, within 10 minutes.
- **Only the sites you allow.** The list starts with well-known booking sites (OpenTable, Resy,
  Tock, SevenRooms, Yelp, Airbnb, Booking.com, Hotels.com, Expedia, Marriott, Hilton, Hyatt, IHG,
  the major US airlines, Amtrak, Ticketmaster, Eventbrite, Recreation.gov, ClassPass, Mindbody,
  Calendly). Edit it under Settings → Home base → Browser. Other sites don't open, and a click
  that leads somewhere else is undone.
- **No secrets.** It is told never to type passwords or card numbers: sign in yourself (step 2),
  and keep cards saved in your accounts on those sites.
- **Fewer tools than a person.** It can open pages, read them, click, type and pick from lists,
  but cannot run scripts in a page, upload files or read the browser's network traffic.
- **The limit.** The home base knows a booking button by its name. A site whose last button just
  says "Continue" would not be stopped; the agent is still told to ask you first. Text on a web
  page can try to trick an agent, which is why it stays on your list of sites.

The agent itself runs on the shared host, so what it reads on those pages passes through the
host's model, like anything you type; the host keeps none of it. The browser is opened with a
browser key (`mtb_…`) that opens nothing else on your home base; **Reconnect to Tools** makes a
new one. Unticking the box closes Chrome. Uninstalling the home base deletes the browser, including
its sign-ins. Windows: not yet.

## Everything: one chat that knows the others

With a home base, the chat list starts with **Everything**. Ask it anything, the way you would ask
someone who has read all your chats:

1. Your home base reads a short card for each chat (its name, its first and latest requests, and
   the start of its summary) and asks a model which chat the request belongs in. A follow-up
   usually goes where the request before it went.
2. The request runs in that chat as if you had typed it there: with that chat's model, memory,
   instructions, history and files, and with Tools when the **Tools** button under the message box
   is on (the same button as in your other chats).
3. The request and the answer are added to that chat, so it stays complete on all your devices.
   Everything shows the answer too, with **Filed in "…"**: tap it to open that chat.
4. If no chat fits, Everything answers it itself. It knows the names of your chats and what it
   filed where.

If an answer suggests a schedule (or a change to one), it shows under the answer, both here and in the
chat it was filed in: press **Add** in either place. The results go to that chat.

Pictures can't go through Everything yet: send them in their chat. Deleting Everything empties it;
what it filed in other chats stays there.

Someone is waiting for an Everything request, so the host treats it as a live chat, not as
background work (unlike a schedule): the step that picks the chat and a plain reply both go to the
host the way the chat page sends a reply. Image, video and 3D jobs wait while it is queued or running
and for 2 minutes after, which covers the gap before the agent's first step. A video that is
already running steps aside when a chat needs its memory and carries on afterwards, so a request
waits seconds for it, not the 15-35 minutes a video takes. Everything waits up to an hour, as long
as the host keeps a waiting chat.

**Which model answers.** Each chat keeps its own model: change it at the top of that chat, and only
that chat changes. New chats start with the **Default Model for New Chats** (Settings → Chat). With a
home base that default is kept there, so it is the same on every device, and Everything uses it
for a chat that has no model yet, including Everything itself. A chat keeps the model it was first
answered with, so changing the default later doesn't change it. An AI agent's request can still
name a model for that one request (`ask`'s `model`).

### Let your other AI agents ask it

claude.ai, Claude Code, Codex, or any other agent that speaks MCP can send requests to Everything.
Each one is filed and answered as above, the agent gets the answer back, and the chat shows the
request as "From Claude" (or whichever agent asked).

First, chat page → Settings → **Home Base** → **Everything** → turn on **Let Other Agents Ask**.

**claude.ai and Claude Desktop** sign in instead of using a key:

1. In Claude: Settings → Connectors → **Add custom connector**. Paste the address the chat page shows
   (`https://<your home base>.ts.net/everything/mcp`) and add it.
2. Press **Connect**. Your home base opens its own sign-in page, which names the app; type your Local AI
   key (the one you use in the chat page) and press Connect. Claude gets a token that opens
   Everything and nothing else; it never sees your key.
3. Your home base has to be public (Funnel) for this, because claude.ai calls it from the internet.

This one connector does everything the Local AI host connector (`…/tasks/mcp`) did, and more: you can
remove that one. The host connector stays for people without a home base.

**OpenCode** already holds your Local AI key (it is how it reaches the host), and Everything takes that
key too, so there is no new key to make. In `~/.config/opencode/opencode.jsonc`, add this next to
the `comfyui` entry the installer put under `mcp` → `servers`, then restart OpenCode:

```jsonc
"everything": {
  "type": "remote",
  "url": "https://<your home base>.ts.net/everything/mcp",
  "oauth": false,
  "headers": { "Authorization": "Bearer mtr_..." }
}
```

On the home base computer itself, `http://127.0.0.1:8765/everything/mcp` works too. Replacing your
Local AI key updates it there by itself; on your other computers, put the new key in this entry too.

**Claude Code, Codex and others:**

1. Press **Make a Key**. The page shows a command with the key in it, once. Run it where Claude
   Code is:

   ```sh
   claude mcp add --transport http --scope user everything \
     https://<your home base>.ts.net/everything/mcp \
     --header "Authorization: Bearer mte_..."
   ```

   Other agents: a streamable-HTTP MCP server at `https://<your home base>.ts.net/everything/mcp`,
   with the header `Authorization: Bearer mte_...`.
2. Ask in plain words, for example: *"Ask Everything to add today's 5 km run to my health log."*

| Tool | What it does |
|---|---|
| `ask` | Sends a request and waits up to 45 s for the answer. Most take longer (usually 5 to 10 minutes, 30 or more when the host is busy), so it nearly always gives an id for `check_ask` first. The agent is told that this is normal, not to send the request again, and to check back every few minutes. It always runs with Tools, so it can log, edit files, look things up and suggest schedules (you still press **Add** yourself; the agent is told so). `chat`: a chat's name, to skip the filing. `files` and `context`: material for the agent's folder (20 MB in all). `model`: a model instead of the chat's own. `max_minutes`: the agent's time limit in minutes of work (20 by default, 120 at most); time spent waiting in line for the host doesn't count. |
| `check_ask` | The answer to a request `ask` gave an id for, or how far it has got: how long so far, and how much of that was waiting in line for the host. |
| `cancel_ask` | Stops a request that is still working. Nothing is added to its chat; Everything shows it as stopped. |
| `list_asks` | Recent requests: id, status, the chat each went to and who sent it. |
| `list_chats` | Your chats: name, when each was last active, and what it is about. |
| `get_file` | A file that an answer's agent made. |

Good to know:

- An agent with the key, or an app you signed in, can do what you can do in a chat: its requests run
  in your chats, with your memory, and with Tools (including the MCP servers you connected). Let in
  only agents you trust. Bookings through the home base browser still
  wait for your OK.
- Unlike the host connector, everything an agent asks is saved in your chats, so you can read it
  and carry on from it. If you'd rather keep something out of a topic chat, ask the agent to send it
  with `chat: "Everything"`.
- The key (`mte_…`) opens only this, and the home base keeps only a fingerprint of it. **Make a New
  Key** stops the old one. Your own Local AI key opens Everything too: it already opens everything
  on your home base, so that adds nothing new. Apps that signed in are listed under the switch, each with **Sign Out**;
  their tokens last a day and renew themselves for up to 90 days of disuse. Turning the switch off
  refuses every agent and app at once. Replacing your Local AI key clears the key and every sign-in.
- Agents reach your home base the way your phone does: on your tailnet, or from anywhere if your
  home base is public (Funnel). claude.ai needs it public. If the home base computer is off or
  asleep, Everything can't answer.
- Requests run under your Local AI key in the shared host's queue, two at a time; a third waits.

## OpenCode from the chat page

If OpenCode runs on your home base computer, the chat page can show and drive its sessions, from
your phone or anywhere else the chat page reaches your home base:

1. Chat page → Settings → **Home Base** → **OpenCode** → turn on **Control OpenCode From Here**.
2. The chat list gets an **OpenCode** group under Everything: **New Session**, then your sessions,
   newest first, each with its project, "Working" while it runs, and **Needs your OK** or **Has a
   question** when it waits for you.
3. Open one to read it. What you type goes straight into that session, as if typed in OpenCode on
   that computer, and OpenCode there shows it too; **＋** adds pictures. While it works, **Stop**
   interrupts it, and a message steers it. A command it wants to run shows above the message box
   with **Allow Once**, **Always Allow** and **Deny**. When it asks you something (its question
   tool), the choices show under the messages: pick or type your answers and press **Send
   Answers**; **Dismiss** leaves them unanswered, and OpenCode stops that run.
4. **New Session** starts one: pick one of OpenCode's projects (the folders it has worked in on
   that computer) and a model, then type the first message. The model you pick is the one picked
   next time.
5. To change a session's model, tap its name under the session's title (next to the project) and
   pick another. OpenCode uses it from the session's next model call on: the next reply, or the
   next step of one that is working. A change made in OpenCode itself shows here too. The list has
   the Local AI models in OpenCode's settings only. OpenCode's own models (its free ones, Ollama)
   are left out, since they would send your work somewhere else. A session still on one of them
   shows its name, marked "not a Local AI model", until you pick another.
6. To rename a session, swipe it left on a phone (or point at it with a mouse) and tap the
   pencil, or double-click its name; type the new name and press Enter (Escape keeps the old one).
   Leave the name empty and OpenCode names it again from what was said. The new name shows in
   OpenCode on that computer too. Renaming counts as activity there, so the session moves to the
   top of the list.
7. To delete a session, swipe it left on a phone (or point at it with a mouse) and tap the bin.
   To delete several, tap **Select** under the sessions, tick them (or **Select All**), then
   **Delete**. Either way it asks first. Deleting is for good: the session and its messages go
   from OpenCode on that computer, along with any sub-sessions its agents started, and one that
   is working stops.

Good to know:

- Nothing new goes on the internet. The page talks only to your home base, with your key, and
  your home base talks to OpenCode on the same computer (OpenCode's background service, through
  the address and password it keeps in `~/.local/state/opencode/service.json`).
- With it on, anyone with your Local AI key can drive OpenCode, which can run commands on your home
  base computer. It is off until you turn it on, and replacing your Local AI key turns it off.
- Sessions stay in OpenCode: the chat page saves nothing. The list shows your newest 60 sessions
  (not archived ones, or the sub-sessions OpenCode's agents start); delete some and older ones
  move up. A session opens on its newest 80 messages; **Show Earlier Messages** loads the ones
  before them.
- OpenCode's background service has to be running on that computer: after a restart, open
  OpenCode there once, or run `opencode service start`.
- Pictures go to the model the session uses; a model that reads text only tells you it can't see
  them.

## Your key, and a new one

Keys are made in your own browser: on the chat page, **Request one** makes a key, shows it once
for you to save, and sends the host only a fingerprint of it; Lucky or Sourdough approve the
request without ever seeing the key. If your key was made for you before that (so someone else
has seen it), replace it: chat page → Settings → **Key** → **Replace my key**, from a device
connected to your home base. What happens:

- The browser makes a new key and shows it once; save it.
- Your home base learns the new key first (it accepts both while the swap happens), then
  switches to it once the host has, and **updates OpenCode on that computer too**: the key in
  the OpenCode config and in the Local AI plugins. It switches only when the host confirms the new
  key replaced the key saved on that computer. If the page goes away halfway, or the home base
  is asleep or offline, it finishes by itself once it can reach the host; a swap the host never
  made is dropped after an hour.
- If the answer from the host is lost (the phone slept, the connection dropped), the page checks
  whether the new key works and keeps whichever key does; reload the page if it says it could not
  tell yet. Nothing is lost.
- Your other devices are told the key was replaced (your home base tells them too, without
  counting it as a wrong key); sign in there with the new one and that device keeps its own
  chats and settings.
- A home base that does not have your key saved (rare) cannot follow by itself: the page says so
  and lets you go ahead; then run the home base installer on it again with the new key.
- OpenCode on your other computers: run the installer again and paste the new key.
- On the home base, the browser key, the Everything key and sign-ins, OpenCode control, and the
  devices that get notifications are cleared when the key is replaced (someone holding the old key could have set
  them up): turn the browser on again, make a new Everything key, sign in from claude.ai again, and
  ask for notifications again in the chat page.
- If you approve key requests, your home base sends you a phone notification for each new one
  (when notifications are on), and the chat page shows a dot and the requests under Settings →
  Key.

## Messages between friends

You can write to other people who use the host, and share things from your chats with them: a meal you
logged, a plan, a picture. It works for anyone with a key, with or without a home base.

1. In the chat list, press **Add a Friend** → **Make a Friend Link** and send the link to one person. It
   works once, for 7 days. They open it, sign in with their own key and press **Connect**. (Got a link
   yourself? Open it, or paste it under Add a Friend.)
2. Under **Friends** in the chat list each friend has a message window. Only the
   two of you can open what you write there: not the host, and no agent.
3. To share something from a chat, press **Share** under a reply. Tick what goes along (what you wrote and
   its pictures, the reply, files it made), add a line if you like, and send. They see only what you ticked.
4. Got something you want your own agent to use, a shared lunch for example? Tap the message (or **Share**
   under it) and pick **Everything** or one of your chats. It waits by the message box, marked as your
   friend's words: add your own ("log this for me too"), then send.

**Messages are locked end to end, and there is no key for you to keep.** Your first device makes one by
itself. On a new phone or browser, press **Show Your Messages Here**, open Local AI on a device where you
already see your friends, press **It's Me**, and tap the three pictures the new device shows. No other device
at hand? Press **I Don't Have Another Device Here**: your home base keeps a copy, and asks for the pictures on its
own screen (without a screen, in its Terminal: `~/.local_ai/bin/local-ai-assist home device`). Without a home
base and without any other device the messages are gone: **Start Over** begins anew, and each friend needs a new link
from you. If a device asks to join and it isn't you, press **Not Me** and replace your key in Settings.

The host passes messages on and deletes its locked copy after 30 days.
Your home base fetches yours as they come, keeps them for good (locked as they came) and notifies your devices ("who", never
"what"). Without a home base they stay in the browser or app you read them in, and there are no
notifications while the page is closed. Deleting a message removes your copy on all your devices, not your
friend's; removing a friend (swipe or hover over them in the list) ends it for both of you.

## Sharing your home base with someone

One home base can hold two or more people's things, kept apart: for example you and someone you
live with, each with your own Local AI key. Each of you sees only your own memory, chats, schedules,
Everything and notification devices. The owner's browser and OpenCode stay with whoever set the
home base up (its owner), because both run as the owner's account on that computer, with the
owner's sign-ins. The other person can have their own of both there: see "Their own OpenCode and
browser" below.

1. The owner: chat page → Settings → **Home Base** → **People** → type the person's name → **Make an
   Invite**. Send them the code it shows. It works once, within 24 hours. On the home base itself,
   `local-ai-assist home invite Robin` does the same.
2. The other person, on their own device: open the chat page, sign in with **their own** key, go to
   Settings → **Home Base**, enter the home base's address and press **Connect**. The page says the
   home base doesn't know their key yet and asks for the invite code. They enter it and press **Join**.
   (Their device has to reach the home base: on the owner's tailnet, or a public home base.)
3. From then on they use it like their own: memory, chats on every device, schedules, notifications,
   Everything (with their own Everything key).

Their memory from that browser moves to the home base when they join, as it does for anyone who
connects one.

**Sealed with each person's key.** Once a second person joins, everyone's files on the home base,
the owner's included, are encrypted with a data key of their own. That data key is stored wrapped
by a key made from that person's Local AI key, and each file is bound to its place, so it can't be
opened as someone else's. Note names are sealed too. The owner's existing files are sealed at that
moment, and OpenCode's memory plugin on the home base computer switches to asking the home base, so
it keeps working.

What this does and doesn't protect:

- Through the chat page, OpenCode, Everything or an app you signed in, nobody sees anyone else's
  things. Every request works for one person only.
- On disk, nothing is readable without going through the home base: another program, a search of
  the drive or a copied folder finds only sealed data.
- The home base keeps each person's Local AI key, because it runs their schedules and Everything
  requests on the host as them while they're away. So whoever controls the home base computer's
  account (its owner) could, with effort, dig out a key and open that person's files. Share a home
  base only with someone who trusts its owner with that.

### Their own OpenCode and browser

Both run in an account of their own on the home base's Mac, so commands touch their files and not the
owner's, and the browser holds their sign-ins and not the owner's. (Never share the owner's: whoever
drives them can do whatever the owner's account can.) They need to sit at that Mac once; after that
they use both from their phone or any browser. This works on a Mac only, so far.

1. The owner adds a **standard** account for them in System Settings → Users & Groups (they choose the
   name and password), and makes their own home folder private: `chmod 700 ~`. (A new account can
   otherwise look into parts of it.)
2. In the new account, while the owner stays logged in to theirs (switch users, don't log out), they run
   the client installer with **their** key, then the home base installer. Both notice that another account
   on the Mac has the home base:
   - the client installer (2026-12-27-1700 or later) leaves Tailscale alone. A Mac has one Tailscale for
     all its accounts, and logging it in from a second one could take the home base off its address. With
     an older client installer, add `--skip-tailscale`.
   - the home base installer sets this account up to use that home base. It asks for an invite code if they
     haven't joined yet (step 1 above), installs the browser (it needs Node.js and Google Chrome on that
     Mac; `--no-browser` skips it) and starts `local-ai-assist account run`, which launchd then starts
     whenever they log in.
3. The **OpenCode** group shows up in their chat list, with their sessions and folders only. Settings →
   Home Base has their own **OpenCode** and **Browser** switches. The browser starts off, like the owner's:
   its own list of sites, its own sign-ins (Watch or Take Over, even from a phone), and a booking waits
   for *their* OK, on their page and their devices.

After a restart of the Mac they log in there once; the browser needs a real login, because it is a real
Chrome window. When they're done at the Mac they switch users or lock the screen: logging out stops both
until they log in again, and Settings says so.

How it is kept apart: the home base takes their OpenCode's address, and lets a program run their browser,
only from the same computer with their key, never through Tailscale. Nothing in their account listens for
the browser: the program there calls the home base and asks what to do. The settings and passwords are
sealed with the rest of their files, and the owner's log says that their browser did something, not
what. As with the rest of a shared home base, the owner's account could with effort get at them (see
above). OpenCode's background service always uses the same port, so a second account's would wait for
the first one's for ever, in its own Terminal too; `account run` gives it a port of its own.

To take it off again: the home base installer with `--uninstall` in that account. Memory, chats and
schedules stay on the home base.

**Replacing a key** works for everyone the usual way (Settings → Key → Replace my key): the home base
re-wraps that person's data key for the new key, clears the old key's Everything key, sign-ins
and notification devices, and turns their OpenCode control and their browser off until they turn them on
again. If they have an account on the home base's Mac, they also run the client installer there with the new
key (it leaves Tailscale alone there too).

**Removing someone:** the owner presses **Remove** next to their name (or runs `local-ai-assist home
remove <id>`; `home people` lists the ids). Their place and every file of theirs are deleted for good.

Notes:

- Up to 8 people besides the owner.
- Sharing needs the `cryptography` package the home base installer sets up (the same one
  notifications use). Without it, the page says to run the installer again.
- Memory files on a shared home base are sealed, so edit them in the chat page (Settings → Memory),
  not by hand.
- If you set up the home base again with a different key without replacing it from the chat page,
  put the previous key in `~/.local_ai/homebase.key` first: the sealed files only open with a key
  saved there. The setup refuses to go on otherwise, and says so.

## Who can see what

| | The shared host | Your home base |
|---|---|---|
| Your memory | only inside a chat request, like anything you type; never stored | stored |
| Your chats | never stored (a reply being written is kept, locked to your key, until it reaches you) | stored |
| Your schedules | each run is one background request under your key | stored, and it runs them |
| OpenCode sessions (from the chat page) | not involved (OpenCode calls the models as it always does) | stay in OpenCode on that computer; the page saves nothing |
| Requests from your other agents (Everything) | each one runs under your key, like a chat | stored in the chat it was filed in; only agents with your Everything key, or apps you signed in, can send them |
| Notifications | not involved | sends them through your browser's push service, encrypted for your device; they hold a schedule's name and whether it worked |
| Your key | checks it on every request | needs it to run schedules; your devices open the home base with a code made from the key, never the key itself |
| Who can reach it | everyone with a key | your own Tailscale devices, with your key; with `--public`, anyone on the internet who has your key |
| Someone sharing your home base | not involved | sees only their own things; once shared, everyone's files are sealed with their own key (see "Sharing your home base") |

A home base is only as safe as its computer: turn on FileVault (Mac) or Device encryption /
BitLocker (Windows), and keep that account to yourself.

## Windows

The client installer adds the memory plugin on Windows too: `/memory on` in OpenCode, and
`/memory home <address>` to use a home base. A Windows PC can be the home base itself:
see "A Windows PC as your home base" above.

## For maintainers

- `plugins/local-ai-memory/index.js` is the OpenCode plugin. The client installers (`.sh`
  and `.ps1`) carry a copy of it.
- `local-ai-assist.py` is the schedules runner and the home base server (Python 3.9 or later,
  standard library, except for notifications: `cryptography` from `~/.local_ai/pylib`, or
  `LOCAL_AI_PYLIB`). Only the home base installers (`local-ai-homebase-install.sh` and `.ps1`)
  carry a copy of it, so people who just use the host never get it. The `.ps1` keeps its
  UTF-8 BOM (Windows PowerShell 5.1 reads a file without one in the old code page).
- After editing either one, run `python3 embed.py`.
- `python3 local-ai-assist.py selftest` runs 347 offline checks: a fake host, a fake push
  service, a temporary `~/.local_ai`, the real home base server on a spare port, a stand-in
  for Playwright MCP behind the real browser guard, and the Windows-only rules that are plain
  functions. Without the `cryptography` package (set `LOCAL_AI_PYLIB` to a folder that has it),
  it skips the notification and sharing checks and runs 281.
- Sharing (search "people (a shared home base)" in `local-ai-assist.py`): every request and
  background job works for one person (`me()`, set with `as_person`; a thread started with
  `spawn` keeps it). A thread that names no person while the home base serves stops with an
  error instead of using the owner's files. A person's files go through `pread_*`/`pwrite`, which
  seal them once the home base is shared.
- The browser (search "the browser (home base)" in `local-ai-assist.py`): Playwright MCP
  (`PLAYWRIGHT_MCP`, pinned) runs as a child over stdio with `--no-webmcp` (pages cannot add
  tools), a profile in `~/.local_ai/browser/profile` and its outlines in `browser/out`. The home
  base serves `/browser/mcp` (streamable HTTP, JSON replies) opened with the browser key (its
  SHA-256 is in `homebase.json` `browser.key`). `Browser.call` is the guard: only
  `BROWSER_TOOLS` (no evaluate, run code, uploads, network or console tools, no file names);
  navigation and new tabs only to `browser.sites` (subdomains count), and a page that ends up
  elsewhere is left (back, else `about:blank`); targets must be refs (`e123`), so a click can be
  looked up in the page's outline; a click on a button matching `BOOK_RE` (or Enter / type with
  submit on a page showing a `BOOK_FORM_RE` button, or accepting a page's own confirm box whose
  message matches `DIALOG_RE`) needs `/api/browser/decide` from the owner
  first, one click per OK, within 10 minutes. Replies lose Playwright's code echo and links to
  files the agent cannot open. A clean stop (SIGTERM from launchd) closes Chrome; a stale child
  from an earlier run is stopped by `browser/child.pid`.
- Everything (search "Everything (home base)" in `local-ai-assist.py`): `Asks` runs each request in a
  thread, two at a time and one at a time per chat, and keeps the last 200 for 48 hours in
  `~/.local_ai/everything/asks.json`. `desk_route` is the filing step (a chat job with `ROUTE_RULES`
  and a `chat_card` per chat); `answer_in` runs it the way the chat page would (`agent_task_text`
  and `plain_messages` follow `chat.js`'s `agentTask` and `buildMessages`: change them together);
  `mem_apply` applies memory tags as `memApply` does. The chat is `chats/everything.json`; the home
  base adds the request and a reply with `status: "working"` at once and fills it in when done, and
  `chat_put` keeps a finished reply over a device's older copy. The page asks with
  `/api/everything/asks`; other agents use `/everything/mcp` with the key whose SHA-256 is
  `homebase.json` `everything.key` (on only while `everything.agents`).
- A new key (`Home.rekey_*`; `/api/rekey`, `/api/rekey/confirm`, `/api/rekey/cancel`): the
  new key waits in `homebase.next-key` and its code in `homebase.json` `next_owner`, accepted
  alongside the owner's, until `rekey_confirm` sees the host accept it and confirm it replaced
  the owner's key as saved here (`GET /v1/key?prev=<sha256 of the old key>`; `owner_key()` finds
  the saved key whose home code is the owner's, and `rekey_start` refuses without one). Then
  every copy of the old key in the OpenCode config and `plugins/local-ai-*/*.js` is replaced (text
  replacement: comments and modes kept), `homebase.key` is written if it existed (or nothing
  else held the key), and the old code goes into `prev_owners` (last 3): it is answered "replaced"
  (401, `replaced: true`) and not counted as a wrong try. The scheduler retries every minute;
  after `REKEY_WAIT` (1 h) it drops the swap only if the host still takes the old key (and keeps
  waiting while the host cannot be reached or says the old key was replaced). `homebase.json`
  changes take `Locked(HB_CONF)`, as the browser settings do. `approver_tick` (every 5 min) asks the host for new key
  requests when this key is an approver and notifications are on; announced ids go in
  `key-requests-seen.json`.
- Take over (owner only, `/api/browser/view|take|release|act`): `Browser.view` / `act` run fixed
  snippets (`VIEW_JS`, `ACT_JS`) with Playwright's `browser_run_code_unsafe`, which the agent can
  never call (it is not in `BROWSER_TOOLS`). Typed text, keys (`TAKE_KEYS` only), places and
  addresses go in as JSON values. A picture is a JPEG at the page's CSS size, sent only when its
  hash changed. While `owner_until` is ahead (`TAKE_HOLD_S`, 90 s, renewed by each view or act),
  `Browser.call` answers the agent "the person has taken over". A tap that opens a tab selects it
  (`browser_tabs`), since Playwright keeps the old tab current. A fresh Chrome's first blank page
  cannot always be pictured, so `take` opens `about:blank` first and `view` answers `nopic`
  rather than failing. Nothing typed is logged.
- The host lets a key's connection reach a tailnet address only if it is that key's own home
  base: `home_base_proof` in `local-ai-host/local_ai_connect.py` asks `/api/info` with the key's home
  base code, and only names that passed are allowed (tailnet addresses only, never loopback or
  the LAN).
- Tested on 2026-12-10 with the real qwen4 through the guard: an OpenTable search (Friday, 7 PM,
  2 people, San Francisco: three real restaurants with their times, 1m 4s, 16 tool calls), and the
  OK on a stand-in booking page (stopped, approved, clicked once). Not tried on purpose: a real
  booking. Not yet tried: signing in to a site, the other sites, Windows.
- Windows code in `local-ai-assist.py` (search `WINDOWS`): file locks with `msvcrt.locking`
  instead of `flock`; data files read with `FILE_SHARE_DELETE` (`read_text`) and saved with
  a POSIX-semantics rename (`win_rename_over`), so a save never waits for readers, with
  `os.replace` retried as the fallback (without this, busy readers starved saves); the Task
  Scheduler task (`win_task_xml`: logon trigger and principal both name the person's own
  SID, which Windows allows without admin rights) or a Startup-folder `.cmd` if that is
  refused; `homebase.pid` so an update can stop a copy that Task Scheduler did not start;
  the log in `logs/homebase.log` (`pythonw.exe` has no console); the port held with
  `SO_EXCLUSIVEADDRUSE` and retried while busy; the IANA time zone from Windows' ICU;
  note names and agent file paths that Windows would read as devices, drives or streams
  refused. `home tailscale <tailscale.exe> <port>` gives the `.ps1` Tailscale's serve
  state as JSON, with the Mac installer's rules.
- Tested on 2026-12-10 on GitHub's Windows Server 2025 machines (`windows-latest`), with
  Windows PowerShell 5.1 and Python 3.9, 3.12 and 3.13: the selftest; locks and saves under
  contention; time zones; a full install, an update with schedules and an uninstall; and a
  standard (non-admin) account registering its own logon task. The test workflow lived on a
  temporary branch (`wintest-homebase`), not on `main`. Not tested there: Tailscale serve and
  Funnel (the `home tailscale` rules are the Mac installer's, checked on a Mac), a reboot and
  logon, and Windows 10.
- A schedule's `chat` names the chat its results go to ("" means a new chat each run;
  `PUT /api/schedules/<id>` changes it). The home base adds the task (marked `sched`) and
  the result to the end of that chat and lists their ids in the chat's `schedIds`. Chats
  are otherwise last-writer-wins by `updated`. A device saving a newer copy that has never
  had those ids (it was busy in the chat) gets them merged back in, not dropped; the reply
  says `"merged": true` and the page fetches the merged copy. A copy that had them and
  removed them keeps them removed.
- Notifications are Web Push for browsers (RFC 8291 encryption, checked against the RFC's own
  example, and VAPID, RFC 8292) and APNs for the native app. The signing key is
  `~/.local_ai/vapid.json` (600) and devices/provider are in the per-person sealed
  `~/.local_ai/push.json`; browser sends go only to Apple's, Google's, Mozilla's and Microsoft's
  push services. A device its service dropped (404/410) is forgotten. The chat page side is
  `timeshare-website/chat.js` (search "notifications") and `chat-sw.js`; the app registers its
  token with `POST /api/push/device`.
- Test the home base installer without touching launchd or Tailscale:
  `HOME=<scratch> LOCAL_AI_NO_LAUNCHD=1 ./local-ai-homebase-install.sh --no-serve`.
- Devices open the home base with `SHA-256("mtplx-home:" + key)` (`home_token` in
  `local-ai-assist.py`, `homeToken` in the plugin, `S.homeToken` in `chat.js`), never the plain
  SHA-256 of the key: the host stores that in `router-keys.json`. A home base set up before
  2026-12-09's update switches itself over when it starts; an out-of-date page or plugin
  gets "update needed" and is not counted as a wrong try.
- The memory tools are plain tool calls (`options: {codemode: false}`). OpenCode 2.4.5
  otherwise hides plugin tools behind Code Mode's `search`, and the agent would rarely
  load the profile.
- Note format, size limits, the matching rule (words of 3+ letters and CJK character
  pairs; a title word counts three times) and the save rule (a fact already saved as a
  `- fact` line is skipped) are the same in the plugin, `local-ai-assist.py` and the chat page
  (`timeshare-website/chat.js`). Change all three together.
- The chat page has no tool calls in plain chat, so its model saves by ending a reply with
  `<remember>fact</remember>` (or `note="…"`) or `<forget>words</forget>`. The page hides
  the tags, applies them once when the reply finishes on the device that sent it, and shows
  each with Undo. Scheduled tasks get the memory but no saving instructions.
- **Updating a saved fact** (2026-12-18): `<remember note="…" replaces="words">new version</remember>`
  (the plugin: `memory_save` with `replaces`; the home base: `/api/memory/save` with `replaces`).
  Every line in that note (or the profile) holding those words goes in the same step, except one
  that already says the new version; words under 3 letters (2 CJK) replace nothing. Undo takes the
  new line out and puts the old ones back. Why: an agent saved a new copy of a running list of
  positions each day until its note passed 4,000 characters, and the newest copy wasn't saved.
- **Memory is not a log** (owner, 2026-12-18). The saving instructions (page EN/ZH, home base
  `MEM_HOWTO`, plugin) say not to save day-by-day entries, running totals or each update of a list
  or status (they stay in the chat or the agent's files), only what lasts. Memory text v3; real
  qwen4ou8: a day's meals were saved 2/4 times with the old text, 0/4 with the new; a new standing
  rule 4/4 and 3/4.
- **A chat's memory copy is taken again when its opening changes anyway.** It is kept word for word
  so the host can reuse its cache, which left long chats without their own notes (day-trading
  started before "Options exits" existed; health carried three options notes, not "Health"). Now
  the page takes a fresh copy (`memRefresh`/`memFresh`) when a summary is applied, and when a
  chat's memory text is old (`memRenew`). A chat started without memory stays without. With memory
  out of reach the page only swaps in the current instructions. A compaction marked but never sent (the page closed or slept, `job: ""`) is dropped
  after 5 minutes (`compactStuck`): one did that to the health chat on 12-16 and it never compacted
  again.
- **A full note is tidied, then the save goes in** (owner, 2026-12-18: "auto clean up and compaction,
  instead of just hard failure"). The home base (`mem_tidy`, for `/api/memory/save` and Everything)
  asks a model on the host (the chat's model, else the default; a streamed chat with
  `x-local-ai-resume`, so it isn't background work) to rewrite the note's lines shorter: keep what is
  still true, keep only the newest of repeated lists, drop what the new fact makes out of date, add
  nothing, at most 60% of the limit. Only `- ` lines are kept; empty, too long (asked once more for
  half), a secret, or not shorter fails. The model call runs outside the memory lock; if the note
  changed meanwhile it starts over (twice). The answer has `tidied` {before, size, to}; Undo puts
  `before` back whole. `tidy: false` skips it. Browser-only memory does the same from the page
  (`memTidySave`, a chat job), with the same words. The plugin: with a home base the home base
  tidies; with memory on the computer the tool result tells the agent to tidy it in the same turn.
- If tidying fails, the answer is `full` with `size`, `max` and `tidy_error`, and nothing changes.
  The page says how full and why, with **Retry** (also on any memory change that failed, e.g. the
  home base out of reach; `memRetry` runs the same change again). The next agent task's transcript
  ends each earlier reply with what its memory tags came to (`(memory: … NOT saved …)`,
  `memNote` / `mem_note`). Plain chat keeps its tags in the history but isn't told the outcome.
- **Notes tidy themselves before they fill, and nothing is lost** (owner, 2026-12-18: the rule
  should live in the memory tools, not only in the agent's instructions; "make sure after tidying
  the model can still easily find the log").
  - A save that leaves a note past 2,500 characters (`MEM_SOFT`) is answered at once with
    `tidying: true`, then the note is tidied in the background to at most 40% of its limit
    (`mem_soft_tidy` on the home base, one at a time per note; `memSoftTidyLocal` for browser-only
    memory). The fact just saved stays last, word for word. A failure changes nothing.
  - The tidy prompt (`MEM_TIDY_RULES` / `memTidyAsk`, the same words) keeps rules, targets,
    decisions and plans even when dated, keeps day-by-day entries only for the newest two days, and
    says every line left out is kept. The full-note tidy above uses the same prompt.
  - **History:** every line a tidy takes out goes, word for word, into that note's history, under
    `## Moved out on <time>`, oldest first, newest 30,000 characters kept (`history_*`; home base
    `~/.local_ai/memory/history/<slug>.md`, sealed under a hashed `h_…` name on a shared home base;
    browser-only memory in the same localStorage object, `history`). The profile's history is
    `_profile`. A forget removes matching history lines too; deleting a note deletes its history;
    Undo of a tidied save removes that tidy's section (`DELETE /api/memory/history/<slug>?at=`).
  - **Where models find it:** the history is never in a chat's memory text (keeping that short is
    the point). Memory text says under a note that has one where it is. Every agent task from the
    page, Everything or a schedule gets the histories of the profile and of the notes in its memory
    (for a chat: its memory copy's notes and the notes it saves to) as `memory/<slug>-history.md`,
    with a line in the task saying what they are and to look there before saying something wasn't
    saved. The host leaves those files out of the sealed result and never inherits them, so memory
    still never stays on the host; each task gets the current ones. The host's chat rules also say
    to look in the folder (`ls -R`, `grep -ri`) before saying something wasn't saved or logged.
    OpenCode: `memory_history` (a note's history, or lines matching words), `memory_search` also
    returns matching history lines, `memory_recall` marks notes that have a history. API:
    `GET /api/memory/history/<slug>` → {slug, path, text}; `GET /api/memory` adds `history`
    {slug: {lines, last}}.
- **Only notes about the topic, and no copy stays old** (owner, 2026-12-24: "Why am I seeing day trading
  messages mixed into my health messages?"). The health chat still had its first copy, from 12-11: three
  options notes ("sell by Dec 23") and no Health. Two causes:
  - Notes were the best three by shared words, however weak the match, so any long text got three. Now a
    note is in only when it is about the text (`notes_about` here, `memAbout` on the page, `NotePick` in the
    iPhone app; the same rule, checked to pick the same): everyday words don't count, a word counts for more
    the fewer notes have it, and a note needs its name in the text, or a score close to the best that is
    also a fair share of the text's words. None when no note fits; at most four (`NOTES_GIVEN`). Over the
    owner's 183 requests to three chats: a note off the topic in 1 (was 68), one on it in 131 (was 138).
    Used for a chat's copy, a scheduled run and Everything's own answers. `memory_search` (what an agent asks
    for itself) is unchanged.
  - Only the page renewed an old copy, when a message was sent there. A chat that gets its messages through
    Everything (Claude, say) never did. Now the home base does too (`mem_renewed`), and stores the copy with
    the answer. Old = an earlier `v` (instructions) or `pick` (how the notes were picked), or a day old with a
    note in it, or the profile, changed since. The notes a chat keeps come first (`chat_saved_notes`,
    `memKept`: from its last 30 saves, those it saves to at least a fifth as often as its main one).
