;==============================================================
;  Discord Message Scheduler  —  AutoHotkey v2
;  Version 1.0
;--------------------------------------------------------------
;  Schedules recurring text + image messages to a specific
;  Discord channel by automating the Discord desktop client
;  (mouse + keyboard + clipboard). No bot, no API token.
;
;  Highlights
;  ----------
;    * Single self-contained .ahk file (no external libraries).
;    * Tasks persisted to config.ini next to the script and
;      automatically re-armed on script restart.
;    * Two scheduling modes per task:
;        - End-by-time  : runs until a specific date/time.
;        - End-by-count : runs exactly N times.
;    * Channel targeting:
;        - Paste a Discord channel URL (precise via the
;          discord:// protocol handler).
;        - Or type a Ctrl+K quick-switcher query.
;    * Live countdown to the next send (banner + per-task).
;    * Play / Stop / Resume / Delete controls operate on the
;      selected task, or on all tasks if nothing is selected.
;    * Newline-safe paste: CRLF normalised to LF so multi-line
;      messages render exactly as typed.
;    * 5-second floor on the interval (Discord rate-limit safety).
;
;  Architecture
;  ------------
;    Boot section          ----- file bottom
;      LoadTasks()             read config.ini into g_Tasks
;      BuildGui()              construct the main window
;      RefreshList()           paint the ListView
;      ResumeAll()             re-arm pending tasks
;      SetTimer UpdateCountdown 1 second tick
;
;    Persistence           ----- IniRead / IniWrite
;    Time helpers          ----- date/time parsing & formatting
;    Discord automation    ----- ActivateDiscord, NavigateByUrl,
;                                PutFileOnClipboard, SendOnce
;    Scheduler             ----- ArmTask / FireTask / StopTask /
;                                ResumeAll, StartCycle (called by ▶ Play / ↻ Resume)
;    GUI                   ----- BuildGui + event handlers
;
;  Requires
;  --------
;    AutoHotkey v2.0+   (https://www.autohotkey.com/)
;    PowerShell (built in on Windows)  - for clipboard image copy
;    Discord desktop client            - for the discord:// link
;
;  Discord ToS note
;  ----------------
;    UI automation of a user account is a grey area. Discord
;    forbids automation that "interferes with the service".
;    Keep intervals reasonable, do not spam, do not run dozens of
;    schedules at once. Your account; your risk. (Bot tokens are
;    the only fully-supported path.)
;==============================================================

#Requires AutoHotkey v2.0
#SingleInstance Force
SetWorkingDir(A_ScriptDir)

; ----- Configuration -----
global g_ConfigFile := A_ScriptDir "\config.ini"
global g_Tasks := []          ; in-memory task list
global g_Timers := Map()      ; task id -> bound SetTimer fn
global g_NextId := 1
global g_MainGui := ""
global g_ListView := ""
global g_StatusBar := ""
global g_CountdownLabel := ""

; Defaults for UX
global g_DefaultIntervalMin := 5
global g_DefaultWindowMin := 10

; ============================================================
; Persistence (INI) — newlines in content are encoded as \\n
; ============================================================

EncodeMultiline(s) {
    s := StrReplace(s, "\", "\\")
    s := StrReplace(s, "`r`n", "\n")
    s := StrReplace(s, "`n", "\n")
    return s
}

DecodeMultiline(s) {
    out := ""
    i := 1
    while (i <= StrLen(s)) {
        ch := SubStr(s, i, 1)
        if (ch = "\" && i < StrLen(s)) {
            nxt := SubStr(s, i+1, 1)
            if (nxt = "n") {
                out .= "`n"
                i += 2
                continue
            } else if (nxt = "\") {
                out .= "\"
                i += 2
                continue
            }
        }
        out .= ch
        i += 1
    }
    return out
}

LoadTasks() {
    global g_Tasks, g_NextId, g_ConfigFile
    g_Tasks := []
    if !FileExist(g_ConfigFile)
        return
    sections := IniRead(g_ConfigFile)
    Loop Parse sections, "`n", "`r"
    {
        section := A_LoopField
        if !RegExMatch(section, "^task_(\d+)$", &m)
            continue
        id := Integer(m[1])
        if id >= g_NextId
            g_NextId := id + 1
        task := Map(
            "id", id,
            "channel", DecodeMultiline(IniRead(g_ConfigFile, section, "channel", "")),
            "content", DecodeMultiline(IniRead(g_ConfigFile, section, "content", "")),
            "imagePath", IniRead(g_ConfigFile, section, "imagePath", ""),
            "startTime", IniRead(g_ConfigFile, section, "startTime", ""),
            "endTime", IniRead(g_ConfigFile, section, "endTime", ""),
            "intervalSec", Integer(IniRead(g_ConfigFile, section, "intervalSec", "60")),
            "status", IniRead(g_ConfigFile, section, "status", "pending"),
            "nextRunAt", IniRead(g_ConfigFile, section, "nextRunAt", ""),
            "lastError", DecodeMultiline(IniRead(g_ConfigFile, section, "lastError", "")),
            "maxFires", Integer(IniRead(g_ConfigFile, section, "maxFires", "0")),
            "fireCount", Integer(IniRead(g_ConfigFile, section, "fireCount", "0"))
        )
        g_Tasks.Push(task)
    }
}

SaveTasks() {
    global g_Tasks, g_ConfigFile
    if FileExist(g_ConfigFile)
        FileDelete(g_ConfigFile)
    for task in g_Tasks {
        section := "task_" task["id"]
        IniWrite(EncodeMultiline(task["channel"]), g_ConfigFile, section, "channel")
        IniWrite(EncodeMultiline(task["content"]), g_ConfigFile, section, "content")
        IniWrite(task["imagePath"], g_ConfigFile, section, "imagePath")
        IniWrite(task["startTime"], g_ConfigFile, section, "startTime")
        IniWrite(task["endTime"], g_ConfigFile, section, "endTime")
        IniWrite(task["intervalSec"], g_ConfigFile, section, "intervalSec")
        IniWrite(task["status"], g_ConfigFile, section, "status")
        IniWrite(task["nextRunAt"], g_ConfigFile, section, "nextRunAt")
        IniWrite(EncodeMultiline(task["lastError"]), g_ConfigFile, section, "lastError")
        IniWrite(task.Has("maxFires") ? task["maxFires"] : 0, g_ConfigFile, section, "maxFires")
        IniWrite(task.Has("fireCount") ? task["fireCount"] : 0, g_ConfigFile, section, "fireCount")
    }
}

FindTask(id) {
    global g_Tasks
    for task in g_Tasks {
        if task["id"] = id
            return task
    }
    return ""
}

RemoveTask(id) {
    global g_Tasks
    for i, task in g_Tasks {
        if task["id"] = id {
            g_Tasks.RemoveAt(i)
            return true
        }
    }
    return false
}

; Reset the auto-increment ID counter to 1 when the task list becomes empty.
; We don't reuse mid-sequence IDs (deleting task #2 of [1,2,3] still leaves the
; next new task as #4) — that would confuse the user about which task is which.
; But once the list is fully empty, restarting numbering at 1 is safe and clean.
MaybeResetNextId() {
    global g_Tasks, g_NextId, g_ConfigFile
    if (g_Tasks.Length = 0) {
        g_NextId := 1
        if FileExist(g_ConfigFile)
            FileDelete(g_ConfigFile)
    }
}

; ============================================================
; Time helpers — AHK stores times as yyyyMMddHHmmss strings.
; ============================================================

Now() => A_Now

ToIso(ahkTime) {
    return FormatTime(ahkTime, "yyyy-MM-dd HH:mm:ss")
}

SecondsUntil(ahkTime) {
    return DateDiff(ahkTime, A_Now, "Seconds")
}

; --- Date/time string parsing (for user-typed Edit fields) ---

; "yyyy-mm-dd" → "yyyyMMdd"  (returns "" on failure)
ParseDateStr(s) {
    s := Trim(s)
    if !RegExMatch(s, "^(\d{4})-(\d{1,2})-(\d{1,2})$", &m)
        return ""
    y := Integer(m[1]), mo := Integer(m[2]), d := Integer(m[3])
    if (mo < 1 || mo > 12 || d < 1 || d > 31)
        return ""
    return Format("{:04}{:02}{:02}", y, mo, d)
}

; "h:mm AM"/"h:mm PM" (case-insensitive, optional space) → "HHmmss"  (returns "")
ParseTimeStr(s) {
    s := Trim(s)
    if !RegExMatch(s, "i)^(\d{1,2}):(\d{1,2})\s*(AM|PM)$", &m)
        return ""
    hr := Integer(m[1]), mn := Integer(m[2])
    ampm := StrUpper(m[3])
    if (hr < 1 || hr > 12 || mn < 0 || mn > 59)
        return ""
    if (ampm = "PM" && hr != 12)
        hr += 12
    if (ampm = "AM" && hr = 12)
        hr := 0
    return Format("{:02}{:02}00", hr, mn)
}

FormatDateInput(ahkTime) {
    return FormatTime(ahkTime, "yyyy-MM-dd")
}

FormatTimeInput(ahkTime) {
    return FormatTime(ahkTime, "h:mm tt")
}

; Pretty "Xh Ym Zs" style countdown.
; Always shows seconds (down to the live tick) so you can SEE the 45s in "5m 45s"
; tick away. Uses the same breakdown as FormatInterval for consistency between the
; "In" column (countdown) and the "Interval" column (the configured cadence).
FormatCountdown(secs) {
    if (secs <= 0)
        return "now"
    secs := Integer(secs)
    h := secs // 3600
    m := (secs - h * 3600) // 60
    s := secs - h * 3600 - m * 60
    if (h > 0)
        return h "h " m "m " s "s"
    if (m > 0)
        return m "m " s "s"
    return s "s"
}

; ============================================================
; Discord automation — find window, jump channel, paste, send
; ============================================================

ActivateDiscord() {
    ; Try Discord desktop first; fall back to browser tab.
    candidates := [
        "ahk_exe Discord.exe",
        "ahk_exe DiscordPTB.exe",
        "ahk_exe DiscordCanary.exe"
    ]
    for hwndCandidate in candidates {
        if WinExist(hwndCandidate) {
            WinActivate(hwndCandidate)
            WinWaitActive(hwndCandidate, , 3)
            return true
        }
    }
    ; Browser fallback — any window with " - Discord" in its title.
    if WinExist("- Discord") {
        WinActivate("- Discord")
        WinWaitActive("- Discord", , 3)
        return true
    }
    return false
}

; Parse the channel field. Returns a Map with either:
;   { type: "url",   guildId: "...", channelId: "..." }   — precise navigation
;   { type: "query", query: "..." }                       — fuzzy Ctrl+K search
ParseChannelInput(input) {
    input := Trim(input)
    ; Full Discord URL: https://discord.com/channels/<guild>/<channel>
    if RegExMatch(input, "i)discord\.com/channels/(@me|\d+)/(\d+)", &m) {
        return Map("type", "url", "guildId", m[1], "channelId", m[2])
    }
    ; Two numeric IDs separated by / or whitespace: "<guild>/<channel>"
    if RegExMatch(input, "^(@me|\d{10,})\s*[/\s]\s*(\d{10,})$", &m) {
        return Map("type", "url", "guildId", m[1], "channelId", m[2])
    }
    ; Otherwise treat as a Ctrl+K search query.
    return Map("type", "query", "query", input)
}

NavigateByUrl(guildId, channelId) {
    ; Discord registers the discord:// protocol. This URL switches the running
    ; desktop client to the exact channel without touching the quick-switcher.
    Run("discord://-/channels/" guildId "/" channelId)
}

; Put a file on the clipboard the way Explorer's Copy does (CF_HDROP),
; so Discord receives it as an attachment when we send Ctrl+V.
PutFileOnClipboard(path) {
    if !FileExist(path)
        throw Error("Image file not found: " path)
    ; Build PowerShell command:  Set-Clipboard -Path 'C:\path\to\image.png'
    ; Single quotes inside the path are doubled (PowerShell's escape for ').
    escapedPath := StrReplace(path, "'", "''")
    psCmd := "Set-Clipboard -Path '" . escapedPath . "'"
    ; Wrap the PowerShell -Command arg in double quotes (escaped as `" in AHK).
    fullCmd := "powershell.exe -NoProfile -WindowStyle Hidden -Command `"" . psCmd . "`""
    RunWait(fullCmd, , "Hide")
}

SendOnce(task) {
    global
    try {
        channel := task["channel"]
        parsed := ParseChannelInput(channel)

        ; 1. Navigate to the channel.
        if (parsed["type"] = "url") {
            ; Precise URL/ID navigation via Discord's protocol handler.
            NavigateByUrl(parsed["guildId"], parsed["channelId"])
            Sleep 700  ; let the desktop client switch
            if !ActivateDiscord()
                throw Error("Discord window not found after navigation. Make sure Discord is installed and open.")
            Sleep 300
        } else {
            ; Fuzzy text query via Ctrl+K quick switcher.
            if !ActivateDiscord()
                throw Error("Discord window not found. Open Discord and try again.")
            Sleep 250
            if (parsed["query"] != "") {
                Send "^k"
                Sleep 400
                Send "^a"
                Sleep 50
                Send "{Delete}"
                Sleep 50
                SetKeyDelay(15, 5)
                SendText(parsed["query"])
                SetKeyDelay(-1, -1)
                Sleep 600
                Send "{Enter}"
                Sleep 600
            }
        }

        ; 3. Make sure focus is on the message box. Esc closes any popovers,
        ;    then a single click into the input region (Discord auto-focuses
        ;    input on channel switch, so usually we can skip the click).
        Send "{Esc}"
        Sleep 100

        ; 4. Image first (if any) — pasting an image opens the upload dialog,
        ;    so we paste text AFTER and send Enter in one go to attach + caption.
        hasImage := (task["imagePath"] != "" && FileExist(task["imagePath"]))
        imageWarning := ""
        if (task["imagePath"] != "" && !hasImage) {
            imageWarning := "Image path no longer exists: " task["imagePath"]
        }

        if (hasImage) {
            PutFileOnClipboard(task["imagePath"])
            Sleep 150
            Send "^v"
            Sleep 600  ; wait for the upload preview to appear
        }

        ; 5. Text content (if any) — put on clipboard, paste.
        if (task["content"] != "") {
            ; Normalize line endings. Windows Multi Edit returns CRLF; Discord
            ; renders CR and LF each as their own break → double newlines.
            content := StrReplace(task["content"], "`r`n", "`n")
            content := StrReplace(content, "`r", "`n")
            A_Clipboard := content
            ClipWait(1)
            Send "^v"
            Sleep 150
        }

        ; 6. Send.
        Send "{Enter}"
        Sleep 250

        return Map("ok", true, "warning", imageWarning)
    } catch as e {
        return Map("ok", false, "error", e.Message)
    }
}

; ============================================================
; Scheduler
; ============================================================

FireTask(id) {
    global g_Timers
    task := FindTask(id)
    if !task
        return
    if (task["status"] = "completed" || task["status"] = "stopped")
        return

    task["status"] := "active"
    UpdateStatusBar("Sending: task #" id " (" task["channel"] ")")
    RefreshList()

    result := SendOnce(task)

    if (result["ok"]) {
        task["lastError"] := result.Has("warning") ? result["warning"] : ""
    } else {
        task["lastError"] := result["error"]
        UpdateStatusBar("Task #" id " failed: " result["error"])
    }

    ; Count the fire (counts attempts, success or fail — same as real sends).
    task["fireCount"] := (task.Has("fireCount") ? task["fireCount"] : 0) + 1

    ; If we hit the count cap (count-mode tasks), stop here.
    if (task.Has("maxFires") && task["maxFires"] > 0 && task["fireCount"] >= task["maxFires"]) {
        task["status"] := "completed"
        task["nextRunAt"] := ""
        SaveTasks()
        RefreshList()
        return
    }

    ; Compute next tick from the scheduled time, not from now (avoid drift).
    prevTick := task["nextRunAt"]
    nextTick := DateAdd(prevTick, task["intervalSec"], "Seconds")
    endTime := task["endTime"]

    if (DateDiff(nextTick, endTime, "Seconds") > 0) {
        task["status"] := "completed"
        task["nextRunAt"] := ""
        SaveTasks()
        RefreshList()
        return
    }

    task["nextRunAt"] := nextTick
    task["status"] := "pending"
    SaveTasks()
    RefreshList()
    ArmTask(task)
}

ArmTask(task) {
    global g_Timers
    id := task["id"]

    ; Clear existing timer if any.
    if g_Timers.Has(id) {
        SetTimer(g_Timers[id], 0)
        g_Timers.Delete(id)
    }

    if (task["status"] = "completed" || task["status"] = "stopped")
        return

    nowStr := A_Now
    endStr := task["endTime"]
    if (DateDiff(nowStr, endStr, "Seconds") >= 0) {
        task["status"] := "completed"
        task["nextRunAt"] := ""
        SaveTasks()
        return
    }

    nextRun := task["nextRunAt"]
    if (nextRun = "")
        nextRun := task["startTime"]

    ; Skip missed ticks (e.g. after script restart).
    while (DateDiff(nowStr, nextRun, "Seconds") > 0) {
        nextRun := DateAdd(nextRun, task["intervalSec"], "Seconds")
    }
    if (DateDiff(nextRun, endStr, "Seconds") > 0) {
        task["status"] := "completed"
        task["nextRunAt"] := ""
        SaveTasks()
        return
    }

    task["nextRunAt"] := nextRun
    task["status"] := "pending"
    SaveTasks()

    delayMs := DateDiff(nextRun, nowStr, "Seconds") * 1000
    if (delayMs < 50)
        delayMs := 50

    boundFn := FireTask.Bind(id)
    g_Timers[id] := boundFn
    SetTimer(boundFn, -delayMs)  ; negative = one-shot
}

; Stop a task and clear its pending timer. The task stays in the list so it can
; be restarted later via ▶ Play / ↻ Resume, or removed via Delete. Completed tasks are
; not transitioned — they remain "completed".
StopTask(id) {
    global g_Timers
    if g_Timers.Has(id) {
        SetTimer(g_Timers[id], 0)
        g_Timers.Delete(id)
    }
    task := FindTask(id)
    if !task
        return
    if (task["status"] != "completed") {
        task["status"] := "stopped"
        task["nextRunAt"] := ""
        SaveTasks()
    }
}

; Called at script startup. Re-arms every non-terminal task (pending / active).
; "Stopped" and "completed" tasks are NOT auto-resumed — they need an explicit
; user action.
ResumeAll() {
    global g_Tasks
    for task in g_Tasks {
        if (task["status"] = "completed" || task["status"] = "stopped")
            continue
        ArmTask(task)
    }
}

; ============================================================
; GUI
; ============================================================


BuildGui() {
    global g_MainGui, g_ListView, g_StatusBar
    ; Standard Windows colors — no BackColor override so Edit/text controls are readable.
    g_MainGui := Gui("+Resize +MinSize780x640", "Discord Message Scheduler")
    g_MainGui.SetFont("s10", "Segoe UI")
    g_MainGui.OnEvent("Close", (*) => ExitApp())

    ; ── Header ──────────────────────────────────────────────────────────────
    g_MainGui.SetFont("s14 Bold")
    g_MainGui.Add("Text", "x15 y10 w550", "Discord Message Scheduler")
    g_MainGui.SetFont("s9 c666666")
    g_MainGui.Add("Text", "x15 y36 w650", "UI-automation sender — make sure Discord is open when a task fires.")
    g_MainGui.SetFont("s10")

    ; ── New task GroupBox ──────────────────────────────────────────────────
    g_MainGui.Add("GroupBox", "x10 y58 w760 h355", " New scheduled task ")

    ; Channel — accepts a Discord channel URL (recommended) OR a Ctrl+K search query
    g_MainGui.Add("Text", "x22  y86  w145 h20", "Channel URL or name:")
    g_MainGui.Add("Edit", "x172 y83  w578 h22 vChannel", "")

    ; Message  (WantReturn so Enter inserts a newline instead of firing Schedule)
    g_MainGui.Add("Text", "x22  y118 w145 h20", "Message:")
    g_MainGui.Add("Edit", "x172 y115 w578 h70 Multi WantReturn vContent", "")

    ; Image
    g_MainGui.Add("Text",   "x22  y202 w145 h20", "Image (optional):")
    g_MainGui.Add("Edit",   "x172 y199 w390 h22 ReadOnly vImagePath", "")
    g_MainGui.Add("Button", "x568 y198 w85  h24", "Browse...").OnEvent("Click", PickImage)
    g_MainGui.Add("Button", "x659 y198 w65  h24", "Clear").OnEvent("Click", ClearImage)

    ; (Start field removed — tasks start when you press ▶ Play, not at scheduling time.)

    ; --- End by: time OR count (mutually exclusive radios) ---
    ;   Radio (x=22 w95) | Date (x=120 w120) | Time (x=247 w110) | Hint (x=367)
    rdoTime := g_MainGui.Add("Radio", "x22  y268 w95  h22 vEndModeTime Checked", "End at:")
    rdoTime.OnEvent("Click", OnEndModeChange.Bind("time"))
    g_MainGui.Add("Edit",  "x120 y265 w120 h22 vEndDate", FormatDateInput(DateAdd(A_Now, g_DefaultWindowMin * 60, "Seconds")))
    g_MainGui.Add("Edit",  "x247 y265 w110 h22 vEndTime", FormatTimeInput(DateAdd(A_Now, g_DefaultWindowMin * 60, "Seconds")))
    g_MainGui.Add("Text",  "x367 y268 w200 c666666", "yyyy-mm-dd     h:mm AM/PM")

    rdoCount := g_MainGui.Add("Radio", "x22  y296 w95  h22 vEndModeCount", "Send")
    rdoCount.OnEvent("Click", OnEndModeChange.Bind("count"))
    g_MainGui.Add("Edit",  "x120 y293 w80  h22 vSendCount Number", "10")
    g_MainGui.Add("Text",  "x208 y296 w120 c666666", "times total")

    ; --- Interval: hours / mins / secs ---
    g_MainGui.Add("Text", "x22  y328 w80  h20", "Interval:")
    g_MainGui.Add("Edit", "x108 y325 w55  h22 vIntervalHours Number", "0")
    g_MainGui.Add("Text", "x167 y328 w50  h20", "hours")
    g_MainGui.Add("Edit", "x222 y325 w55  h22 vIntervalMins Number", String(g_DefaultIntervalMin))
    g_MainGui.Add("Text", "x281 y328 w50  h20", "mins")
    g_MainGui.Add("Edit", "x331 y325 w55  h22 vIntervalSecs Number", "0")
    g_MainGui.Add("Text", "x390 y328 w50  h20", "secs")

    ; --- Schedule button (below GroupBox) ---
    g_MainGui.Add("Button", "x325 y420 w130 h32 Default", "Schedule").OnEvent("Click", OnSchedule)

    ; ── Task list GroupBox ────────────────────────────────────────────────
    g_MainGui.Add("GroupBox", "x10 y463 w760 h230", " Scheduled tasks ")
    g_CountdownLabel := g_MainGui.Add("Text", "x20 y485 w740 h20 c0066cc", "No active tasks.")
    g_MainGui.SetFont("s10")
    ; "Countdown" — live ticking time-until-next-send. After every fire this
    ; column resets to exactly the Interval and counts down to 0, fires, repeats.
    ; (The very first countdown is time-until-Start, since that's when fire #1
    ; happens; from fire #2 onwards it's always Interval-on-the-dot.)
    g_ListView := g_MainGui.Add("ListView", "x20 y510 w740 h130 Grid",
        ["ID", "Channel", "Status", "Next run", "Countdown", "Progress", "Interval"])
    g_ListView.ModifyCol(1, 38)
    g_ListView.ModifyCol(2, 150)
    g_ListView.ModifyCol(3, 80)
    g_ListView.ModifyCol(4, 135)
    g_ListView.ModifyCol(5, 110)   ; live countdown — fits "59m 59s" / "1h 5m 45s"
    g_ListView.ModifyCol(6, 75)
    g_ListView.ModifyCol(7, 110)   ; interval — fits "1h 5m 45s"
    g_ListView.OnEvent("DoubleClick", OnListDoubleClick)

    ; --- Task management buttons.
    ;     With a row selected → operate on that one task.
    ;     With nothing selected → operate on ALL applicable tasks.
    g_MainGui.Add("Button", "x20  y646 w90 h30", "▶ Play").OnEvent("Click", OnPlayClicked)
    g_MainGui.Add("Button", "x115 y646 w90 h30", "⏸ Stop").OnEvent("Click", OnStopClicked)
    g_MainGui.Add("Button", "x210 y646 w90 h30", "↻ Resume").OnEvent("Click", OnResumeClicked)
    g_MainGui.Add("Button", "x305 y646 w110 h30", "🗑 Delete").OnEvent("Click", OnDeleteClicked)
    g_MainGui.Add("Button", "x420 y646 w90 h30", "Refresh").OnEvent("Click", (*) => RefreshList())

    ; ── Status bar ─────────────────────────────────────────────────────────
    g_StatusBar := g_MainGui.Add("StatusBar")
    g_StatusBar.SetText(" Ready.")

    g_MainGui.Show("w780 h720")

    ; Apply the initial radio state (EndModeTime is Checked → grey out SendCount).
    OnEndModeChange()
}

; Force mutual exclusivity between EndModeTime and EndModeCount, and grey out
; the fields that don't apply to the currently chosen mode.
;
; Called two ways:
;   - From a radio click, bound with "time" or "count" → set that radio on,
;     the other off, and update Enabled state.
;   - Manually with no args after Show() → just sync Enabled state to whichever
;     radio happens to be Checked.
OnEndModeChange(which := "", *) {
    global g_MainGui
    if !g_MainGui
        return
    if (which = "time") {
        g_MainGui["EndModeTime"].Value  := 1
        g_MainGui["EndModeCount"].Value := 0
    } else if (which = "count") {
        g_MainGui["EndModeTime"].Value  := 0
        g_MainGui["EndModeCount"].Value := 1
    }
    isTime := g_MainGui["EndModeTime"].Value
    g_MainGui["EndDate"].Enabled   := isTime
    g_MainGui["EndTime"].Enabled   := isTime
    g_MainGui["SendCount"].Enabled := !isTime
}

UpdateStatusBar(msg) {
    global g_StatusBar
    if (g_StatusBar)
        g_StatusBar.SetText(" " msg)
}

; Rebuild the entire ListView from g_Tasks. Cheap for ~tens of rows.
; Does NOT call UpdateCountdown (UpdateCountdown calls us — would recurse).
RefreshList() {
    global g_ListView, g_Tasks
    if !g_ListView
        return
    g_ListView.Delete()
    for task in g_Tasks {
        statusDisplay := task["status"]
        if (task["lastError"] != "")
            statusDisplay .= " ⚠"
        nextRunDisplay := task["nextRunAt"] = "" ? "—" : FormatTime(task["nextRunAt"], "MM-dd HH:mm:ss")
        ; Countdown column rules:
        ;   stopped              → static interval value (no ticking — task isn't running).
        ;   pending / active     → live countdown = nextRunAt − now (ticks every 1 s).
        ;   completed            → "—" (cycle finished).
        if (task["status"] = "stopped") {
            countdownDisplay := FormatInterval(task["intervalSec"])
            nextRunDisplay   := "—"   ; nothing scheduled while stopped
        } else if (task["nextRunAt"] != "" && (task["status"] = "pending" || task["status"] = "active")) {
            secs := DateDiff(task["nextRunAt"], A_Now, "Seconds")
            countdownDisplay := FormatCountdown(secs)
        } else {
            countdownDisplay := "—"
        }
        fc := task.Has("fireCount") ? task["fireCount"] : 0
        mf := task.Has("maxFires")  ? task["maxFires"]  : 0
        progressDisplay := mf > 0 ? (fc "/" mf) : (fc " sent")
        intvDisplay := FormatInterval(task["intervalSec"])
        g_ListView.Add(, task["id"], task["channel"], statusDisplay, nextRunDisplay, countdownDisplay, progressDisplay, intvDisplay)
    }
}

; Update the headline "Next send in: ..." label AND the per-row countdown.
; Called every 1 s by SetTimer. Wrapped in try/catch so a single bad iteration
; cannot kill the timer.
UpdateCountdown() {
    global g_Tasks, g_CountdownLabel
    try {
        if !g_CountdownLabel
            return

        ; Banner label — find soonest task and format.
        soonestTask := ""
        soonestSec := 999999999
        for task in g_Tasks {
            if (task["status"] != "pending" && task["status"] != "active")
                continue
            if (task["nextRunAt"] = "")
                continue
            secs := DateDiff(task["nextRunAt"], A_Now, "Seconds")
            if (secs < soonestSec) {
                soonestSec := secs
                soonestTask := task
            }
        }
        if (soonestTask = "") {
            g_CountdownLabel.Text := "  No active tasks."
        } else {
            label := "  ⏱ Next send in " FormatCountdown(soonestSec)
            label .= "   (Task #" soonestTask["id"]
            if (soonestTask["channel"] != "")
                label .= " → " soonestTask["channel"]
            label .= ")"
            g_CountdownLabel.Text := label
        }

        ; Update every row's "In" column (and everything else) via a full rebuild.
        RefreshList()
    } catch as e {
        ; Swallow — the timer must survive transient errors.
    }
}

; Convert a raw second-count back into a human-readable "Xh Xm Xs" string.
; Matches the three-field interval input so what you typed is what you see in the list.
; Leading zero components are omitted only when ALL higher components are also zero
; (i.e. "5s" for 5 seconds, "2m 30s" for 150 seconds, "1h 0m 5s" for 3605 seconds).
FormatInterval(sec) {
    sec := Integer(sec)
    h   := sec // 3600
    m   := (sec - h * 3600) // 60
    s   := sec - h * 3600 - m * 60
    if (h > 0)
        return h "h " m "m " s "s"
    if (m > 0)
        return m "m " s "s"
    return s "s"
}

; ----- Event handlers -----

PickImage(*) {
    global g_MainGui
    selected := FileSelect(1, , "Choose an image", "Images (*.png; *.jpg; *.jpeg; *.gif)")
    if (selected != "") {
        g_MainGui["ImagePath"].Value := selected
    }
}

ClearImage(*) {
    global g_MainGui
    g_MainGui["ImagePath"].Value := ""
}

; Schedule = save the task config and put it in the "stopped" pile.
; The countdown does NOT start ticking here. The user explicitly clicks ▶ Play
; to begin firing. Everything else (Interval, End at / Send N times) is
; captured now but only used once Play kicks off the cycle.
OnSchedule(*) {
    global g_MainGui, g_Tasks, g_NextId
    saved := g_MainGui.Submit(false)

    intervalSec := IntervalSecondsFromForm(saved.IntervalHours, saved.IntervalMins, saved.IntervalSecs)

    ; "startTime" is now just a reference timestamp for end-time math (count mode)
    ; — it's not an actual scheduled fire time. We use "now" as a placeholder.
    startStr := A_Now

    ; Determine end mode: by time, or by count.
    useTimeMode := saved.EndModeTime
    maxFires := 0
    endStr := ""

    if (useTimeMode) {
        endDate := ParseDateStr(saved.EndDate)
        endTimeStr := ParseTimeStr(saved.EndTime)
        if (endDate = "" || endTimeStr = "") {
            MsgBox("End date/time is invalid.`nUse 'yyyy-mm-dd' and 'h:mm AM/PM'.", "Cannot schedule", 16)
            return
        }
        endStr := endDate . endTimeStr
    } else {
        ; Count mode — derive a generous end time = now + count*interval + 1 day buffer.
        ; (Exact stop is enforced by maxFires; endTime is just an upper bound.)
        n := Integer(saved.SendCount)
        if (n < 1) {
            MsgBox("Send count must be at least 1.", "Cannot schedule", 16)
            return
        }
        if (intervalSec < 5) {
            MsgBox("Interval must be at least 5 seconds.", "Cannot schedule", 16)
            return
        }
        maxFires := n
        endStr := DateAdd(startStr, n * intervalSec + 86400, "Seconds")
    }

    ; Cheap inline validation (we no longer require a future start time).
    if (Trim(saved.Channel) = "") {
        MsgBox("Channel query is required.", "Cannot schedule", 16)
        return
    }
    if (Trim(saved.Content) = "" && saved.ImagePath = "") {
        MsgBox("Provide a message or attach an image.", "Cannot schedule", 16)
        return
    }
    if (intervalSec < 5) {
        MsgBox("Interval must be at least 5 seconds (Discord rate-limit safety).", "Cannot schedule", 16)
        return
    }
    if (useTimeMode && DateDiff(endStr, A_Now, "Seconds") <= 0) {
        MsgBox("End time is already in the past.", "Cannot schedule", 16)
        return
    }
    if (saved.ImagePath != "" && !FileExist(saved.ImagePath)) {
        MsgBox("Image file not found: " saved.ImagePath, "Cannot schedule", 16)
        return
    }

    task := Map(
        "id", g_NextId,
        "channel", saved.Channel,
        "content", saved.Content,
        "imagePath", saved.ImagePath,
        "startTime", startStr,
        "endTime",   endStr,
        "intervalSec", intervalSec,
        "status", "stopped",   ; ← parked. ▶ Play starts the cycle.
        "nextRunAt", "",
        "lastError", "",
        "maxFires", maxFires,
        "fireCount", 0
    )
    g_NextId += 1
    g_Tasks.Push(task)
    SaveTasks()
    ; NOTE: no ArmTask() call here. The countdown is silent until Play.
    RefreshList()
    UpdateStatusBar("Task #" task["id"] " saved. Press ▶ Play to start firing.")

    ; Clear message + image so next task starts fresh.
    g_MainGui["Content"].Value := ""
    g_MainGui["ImagePath"].Value := ""
}

; ----- Task management button handlers -----
; Each button has the same selection-aware shape:
;   - If a row is selected → operate on that task.
;   - If nothing is selected → operate on ALL applicable tasks.

; Get the currently selected task id, or 0 if none.
GetSelectedId() {
    global g_ListView
    row := g_ListView.GetNext(0)
    if !row
        return 0
    return Integer(g_ListView.GetText(row, 1))
}

; ▶ Play  ─ START the recurring cycle for task(s):
;           1. Fire the first message NOW.
;           2. Set Countdown = Interval and start ticking down.
;           3. At 0 → fire → reset Countdown to Interval → tick → fire → ...
;           Selected → that task only.  None → every stopped task.
OnPlayClicked(*) {
    global g_Tasks
    id := GetSelectedId()

    if (id) {
        task := FindTask(id)
        if !task {
            UpdateStatusBar("Task #" id " not found.")
            return
        }
        UpdateStatusBar("▶ Starting task #" id " — switch to Discord!")
        Sleep 1500   ; runway to switch focus
        StartCycle(task)
        return
    }

    ; No selection → start every stopped task, sequentially.
    candidates := []
    for task in g_Tasks {
        if (task["status"] = "stopped")
            candidates.Push(task)
    }
    if (candidates.Length = 0) {
        UpdateStatusBar("No stopped tasks to start. (Already running ones are unaffected.)")
        return
    }
    UpdateStatusBar("▶ Starting " candidates.Length " task(s) — switch to Discord!")
    Sleep 2000
    for task in candidates {
        StartCycle(task, false)
        Sleep 1200   ; let Discord settle between first-fires
    }
    UpdateStatusBar("▶ All " candidates.Length " task(s) started.")
}

; Kick off (or restart) a task's recurring cycle: fire once now, then arm the
; timer so the next fire is exactly intervalSec away. From this moment the
; Countdown column reads exactly the interval and ticks down to zero.
StartCycle(task, announce := true) {
    ; 1. Fire #1 right now.
    result := SendOnce(task)
    if (result["ok"]) {
        task["lastError"] := result.Has("warning") ? result["warning"] : ""
    } else {
        task["lastError"] := result["error"]
        if (announce)
            UpdateStatusBar("✗ Task #" task["id"] " failed: " result["error"])
    }
    task["fireCount"] := (task.Has("fireCount") ? task["fireCount"] : 0) + 1

    ; 2. Already hit the count cap? Mark completed, no timer.
    if (task.Has("maxFires") && task["maxFires"] > 0 && task["fireCount"] >= task["maxFires"]) {
        task["status"]    := "completed"
        task["nextRunAt"] := ""
        SaveTasks()
        RefreshList()
        if (announce)
            UpdateStatusBar("✓ Task #" task["id"] " sent once — count limit reached.")
        return
    }

    ; 3. Arm the next fire EXACTLY one interval from now. This is what makes
    ;    Countdown = Interval on the dot immediately after a fire.
    nextTick := DateAdd(A_Now, task["intervalSec"], "Seconds")

    ; If we'd overshoot the end time, stop here.
    if (DateDiff(nextTick, task["endTime"], "Seconds") > 0) {
        task["status"]    := "completed"
        task["nextRunAt"] := ""
        SaveTasks()
        RefreshList()
        if (announce)
            UpdateStatusBar("✓ Task #" task["id"] " sent once — end time reached.")
        return
    }

    task["status"]    := "pending"
    task["nextRunAt"] := nextTick
    SaveTasks()
    ArmTask(task)
    RefreshList()
    if (announce)
        UpdateStatusBar("▶ Task #" task["id"] " running. Next fire in " FormatInterval(task["intervalSec"]) ".")
}

; ⏸ Stop  ─ pause task(s). They can be Resumed later.
;            Selected → that task only.  None → every running task.
OnStopClicked(*) {
    global g_Tasks
    id := GetSelectedId()

    if (id) {
        StopTask(id)
        RefreshList()
        UpdateStatusBar("⏸ Task #" id " stopped.")
        return
    }

    count := 0
    for task in g_Tasks {
        if (task["status"] = "pending" || task["status"] = "active") {
            StopTask(task["id"])
            count += 1
        }
    }
    RefreshList()
    UpdateStatusBar(count > 0 ? ("⏸ Stopped " count " task(s).") : "Nothing was running.")
}

; ↻ Resume  ─ same effect as ▶ Play (fire now, then countdown = interval, tick down).
;              Kept as a separate button because "Resume" reads more naturally for
;              tasks that were previously running and got Stopped.
OnResumeClicked(*) {
    global g_Tasks
    id := GetSelectedId()

    if (id) {
        task := FindTask(id)
        if !task {
            UpdateStatusBar("Task #" id " not found.")
            return
        }
        if (task["status"] != "stopped") {
            UpdateStatusBar("Task #" id " is not stopped (nothing to resume).")
            return
        }
        UpdateStatusBar("↻ Resuming task #" id " — switch to Discord!")
        Sleep 1500
        StartCycle(task)
        return
    }

    candidates := []
    for task in g_Tasks {
        if (task["status"] = "stopped")
            candidates.Push(task)
    }
    if (candidates.Length = 0) {
        UpdateStatusBar("No stopped tasks to resume.")
        return
    }
    UpdateStatusBar("↻ Resuming " candidates.Length " task(s) — switch to Discord!")
    Sleep 2000
    for task in candidates {
        StartCycle(task, false)
        Sleep 1200
    }
    UpdateStatusBar("↻ Resumed " candidates.Length " task(s).")
}

; 🗑 Delete  ─ remove task(s) from the list (irreversible).
;              Selected → that task only.  None → only completed/stopped tasks
;              (active tasks must be Stopped first to avoid surprise deletions).
OnDeleteClicked(*) {
    global g_Tasks
    id := GetSelectedId()

    if (id) {
        StopTask(id)
        RemoveTask(id)
        SaveTasks()
        MaybeResetNextId()
        RefreshList()
        UpdateStatusBar("🗑 Task #" id " removed.")
        return
    }

    ; No selection → only sweep terminal/inactive tasks to be safe.
    toRemove := []
    for task in g_Tasks {
        if (task["status"] = "completed" || task["status"] = "stopped")
            toRemove.Push(task["id"])
    }
    if (toRemove.Length = 0) {
        UpdateStatusBar("Nothing to delete. Select a row, or Stop active tasks first.")
        return
    }
    for tid in toRemove {
        StopTask(tid)
        RemoveTask(tid)
    }
    SaveTasks()
    MaybeResetNextId()
    RefreshList()
    UpdateStatusBar("🗑 Removed " toRemove.Length " completed/stopped task(s).")
}

OnListDoubleClick(LV, row) {
    if !row
        return
    id := Integer(LV.GetText(row, 1))
    task := FindTask(id)
    if !task
        return
    detail := "Task #" id "`n"
        . "Channel: " task["channel"] "`n"
        . "Content: " task["content"] "`n"
        . "Image:   " (task["imagePath"] = "" ? "(none)" : task["imagePath"]) "`n"
        . "Window:  " FormatTime(task["startTime"], "yyyy-MM-dd HH:mm") " → "
        . FormatTime(task["endTime"], "yyyy-MM-dd HH:mm") "`n"
        . "Interval: " FormatInterval(task["intervalSec"]) "`n"
        . "Status:  " task["status"] "`n"
        . "Last error: " (task["lastError"] = "" ? "(none)" : task["lastError"])
    MsgBox(detail, "Task details", 64)
}

; ----- Validation -----

; Sum the three interval inputs into total seconds. Treats empty fields as 0.
IntervalSecondsFromForm(hours, mins, secs) {
    h := (hours = "") ? 0 : Integer(hours)
    m := (mins  = "") ? 0 : Integer(mins)
    s := (secs  = "") ? 0 : Integer(secs)
    if (h < 0)
        h := 0
    if (m < 0)
        m := 0
    if (s < 0)
        s := 0
    return h * 3600 + m * 60 + s
}

; ============================================================
; Boot
; ============================================================

LoadTasks()
BuildGui()
RefreshList()
ResumeAll()
SetTimer(UpdateCountdown, 1000)
UpdateStatusBar("Loaded " g_Tasks.Length " task(s).")
