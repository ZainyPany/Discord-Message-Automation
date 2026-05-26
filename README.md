# Discord Message Scheduler (AutoHotkey edition)

A single-file Windows scheduler that **types** your scheduled messages into Discord by automating the desktop app — no bot, no API token, no account credentials. Acts like a fancy TinyTask that knows the calendar.

- One `.ahk` file. No installer, no node_modules, no servers.
- ~30 KB of script. ~1 MB if you compile it to a stand-alone `.exe` with Ahk2Exe.
- Tasks persist between launches in `config.ini` next to the script.

---

## ⚠️ Read this first — Discord ToS

Discord's Terms of Service forbid "automating user interactions" in ways that interfere with the service. This tool simulates **keyboard and mouse** events on the local machine, which is technically indistinguishable from a fast typist. That makes the risk substantially lower than API-based self-bots (which Discord can detect by token/traffic patterns) — but **the risk is not zero**.

Best practice: keep intervals reasonable (≥ 5 seconds — the app enforces this as a safety rail), don't post identical spam, don't run dozens of schedules in parallel, don't use it in servers where you don't have permission. Your account; your call.

---

## Install

1. Download **AutoHotkey v2** from https://www.autohotkey.com/ → run the installer (default options are fine).
2. Save `DiscordScheduler.ahk` anywhere you like — e.g. on your Desktop.
3. Double-click the `.ahk` file to launch.

(Optional: right-click the script → **Compile Script** to produce a stand-alone `.exe` you can pin to the Start menu.)

---

## How to use

1. **Open Discord** (desktop app, PTB, Canary, or the browser tab — all are auto-detected).
2. Double-click `DiscordScheduler.ahk` to open the scheduler window.
3. Fill the form:
   - **Channel URL or name:** **Recommended** — paste the full Discord URL of the target channel, e.g.
     `https://discord.com/channels/740566841801310218/1495164317237248220`
     (right-click any channel in Discord → **Copy Link**). This jumps directly to the exact channel via Discord's `discord://` protocol — no fuzzy matching.
     Alternatively, type a plain search query (e.g. `general`) and it will use Discord's **Ctrl+K** quick-switcher. That's fuzzy — if multiple channels match, only the top result is used, so URLs are safer.
   - **Message:** what you want to send. Multi-line is fine.
   - **Image (optional):** Browse to a `.png`/`.jpg`/`.gif`. It's pasted as an attachment, not a link.
   - **Start:** when the scheduler will fire its first message. Format: `yyyy-mm-dd` + `h:mm AM/PM` (e.g. `2026-05-24` and `11:30 PM`).
   - **End mode** — pick one:
     - **End at:** fires repeatedly until this date/time is reached.
     - **Send N times:** fires exactly N times, then stops. The "end" is computed from start + interval × (N−1) + 1 s buffer.
   - **Interval:** how long between fires — separate fields for **hours**, **mins**, **secs**. The list shows the same breakdown (e.g. `5m 30s`, `1h 0m 0s`).
4. Click **Schedule**. The task appears in the list below with a live countdown.
5. When the time comes, the scheduler will:
   - Bring Discord to the foreground
   - Navigate to the target channel (URL protocol or Ctrl+K search)
   - Paste the image (if any), then the text, then press Enter

---

## Task management buttons

All buttons are **selection-aware**: if a row is selected in the list they act on that one task; if nothing is selected they act on **all** applicable tasks.

| Button | Selected row | Nothing selected |
|---|---|---|
| **▶ Play** | Fire that task once right now | Fire all tasks once, sequentially |
| **⏸ Stop** | Pause that task (can be resumed) | Pause every running task |
| **↻ Resume** | Re-arm that stopped task | Re-arm every stopped task |
| **🗑 Delete** | Remove that task permanently | Remove only completed/stopped tasks (active must be stopped first) |
| **Refresh** | — | Redraw the list |

- **▶ Play** has a 1.5–2 s grace period before it fires — use it to switch focus away from the scheduler window. Key events go to whichever window is in focus.
- **⏸ Stop** sets the task status to `stopped`. Missed intervals during a stop are **not** back-filled when you resume — the next fire is computed forward from the current time on the original cadence.
- Double-click any row to see full task details and the last error message (if any).

---

## Status badge guide

| Badge | Meaning |
|---|---|
| `pending` | Armed — waiting for its next fire time |
| `active` | Currently firing (sending to Discord) |
| `completed` | All scheduled sends done |
| `stopped` | Manually paused by the user |
| `pending ⚠` / `active ⚠` | Running but the last send produced a warning (e.g. image file missing) |

---

## Closing and restarting

Closing the scheduler window stops all schedules. Reopen it and every **pending/active** task resumes automatically. Missed ticks during downtime are **skipped** (not back-filled) — the scheduler picks up from the next future tick on the original cadence.

**Stopped** tasks are not auto-resumed on restart — use **↻ Resume** to bring them back.

---

## Where things live

```
DiscordScheduler.ahk    # the whole program
config.ini              # auto-created next to the script; holds your tasks
                        # (gitignore this if you check the script into version control)
```

No data ever leaves your machine. No tokens or credentials are involved.

---

## Limitations & known quirks

- **Discord must be open** when a task fires. If it's not running, the task logs an error in `Last error` and waits for the next interval.
- The channel switcher is **fuzzy** — if your query matches multiple channels, the top result wins. Use a full URL for precise targeting.
- The clipboard is **overwritten** at fire time (text or image). If you had something important on the clipboard, copy it back manually after the send.
- Multi-monitor / RDP weirdness: `SetForegroundWindow` can be restricted by Windows focus-stealing rules. If activation fails, click into Discord once and try again.
- Sub-5-second intervals are blocked by the form. Don't circumvent this — Discord will rate-limit you and may flag the account.
- **Don't grab focus mid-fire** — the scheduler uses keyboard/clipboard automation, so key events go to whichever window is active. The ▶ Play button has a short delay to let you switch focus.
