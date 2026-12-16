# WC3 Editor Sounds - Windows installer
# Plays Warcraft-3-style sounds in Cursor, VS Code and Claude Code.
# Run:       irm https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.ps1 | iex
# Theme/uninstall: & ([scriptblock]::Create((irm .../install.ps1))) --theme orc

param()

$ErrorActionPreference = "Stop"

$VERSION     = "2.5.0"
$EXT_VERSION = "2.0.0"   # VS Code extension (.vsix) version; bumped separately when extension/ changes
$REPO_URL    = if ($env:WC3_REPO_URL) { $env:WC3_REPO_URL } else { "https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main" }
$GNOME_CLIPS = 8         # sounds/gnome/gnome1..N.wav (Barony idle + spot voices; death screams left out)

# ---------------------------------------------------------------------------
# Args
# ---------------------------------------------------------------------------
$THEME = $env:WC3_THEME
$GNOME = ($env:WC3_GNOME -ne "0")
$DO_UNINSTALL = $false
for ($i = 0; $i -lt $args.Count; $i++) {
    switch ($args[$i]) {
        "--uninstall" { $DO_UNINSTALL = $true }
        "-u"          { $DO_UNINSTALL = $true }
        "--theme"     { $THEME = $args[$i + 1]; $i++ }
        "--no-gnome"  { $GNOME = $false }
        default {
            if ($args[$i] -like "--theme=*") { $THEME = $args[$i].Split("=")[1] }
            else { Write-Host "Ignoring $($args[$i]): choosing sound packs by flag is not available on Windows yet (installing wc3 + gnome)." -ForegroundColor Yellow }
        }
    }
}

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
$CONFIG_DIR        = "$env:LOCALAPPDATA\wc3-sounds"
$SOUNDS_DIR        = "$CONFIG_DIR\sounds"
$CLAUDE_HOOK_DIR   = "$CONFIG_DIR\claude-hooks"
$CONFIG_FILE       = "$CONFIG_DIR\version.txt"
$THEME_FILE        = "$CONFIG_DIR\theme.txt"
$CURSOR_HOOKS_DIR  = "$env:USERPROFILE\.cursor\hooks"
$CURSOR_HOOKS_FILE = "$env:USERPROFILE\.cursor\hooks.json"
$CLAUDE_SETTINGS   = "$env:USERPROFILE\.claude\settings.json"
$COPILOT_HOOKS_FILE = "$env:USERPROFILE\.copilot\hooks\wc3-sounds.json"   # VS Code Copilot agent hooks (a file we own)
$CURSOR_PATH       = "$env:LOCALAPPDATA\Programs\cursor\Cursor.exe"
if (-not (Test-Path $CURSOR_PATH)) { $CURSOR_PATH = "$env:USERPROFILE\AppData\Local\Programs\cursor\Cursor.exe" }

# ---------------------------------------------------------------------------
# Claude settings.json merge — preserves existing user hooks
#   Map: @{ "<HookEvent>" = @{ cmd = "C:\path\hook.bat"; matcher = "Write|Edit" } }  (matcher optional)
# ---------------------------------------------------------------------------
function Merge-ClaudeHooks {
    param([string]$Mode, [hashtable]$Map)
    if (Test-Path $CLAUDE_SETTINGS) {
        try { $json = Get-Content $CLAUDE_SETTINGS -Raw | ConvertFrom-Json -ErrorAction Stop }
        catch { return $false }
    } else { $json = [PSCustomObject]@{} }
    if (-not ($json.PSObject.Properties.Name -contains 'hooks') -or $null -eq $json.hooks) {
        $json | Add-Member -NotePropertyName hooks -NotePropertyValue ([PSCustomObject]@{}) -Force
    }
    foreach ($event in $Map.Keys) {
        $spec = $Map[$event]
        $cmd = $spec.cmd
        $existing = @()
        if (($json.hooks.PSObject.Properties.Name -contains $event) -and $json.hooks.$event) {
            # Drop our command only: an entry may also hold the user's own hooks; it goes away once empty
            $existing = @(foreach ($entry in @($json.hooks.$event)) {
                $old = @($entry.hooks)
                $new = @($old | Where-Object { $_.command -ne $cmd })
                if ($new.Count -eq $old.Count) { $entry }
                elseif ($new.Count -gt 0) { $entry.hooks = $new; $entry }
            })
        }
        if ($Mode -eq 'add') {
            $entry = [ordered]@{}
            if ($spec.matcher) { $entry.matcher = $spec.matcher }
            $entry.hooks = @([PSCustomObject]@{ type = 'command'; command = $cmd })
            $existing = @($existing) + [PSCustomObject]$entry
        }
        if ($existing.Count -gt 0) {
            $json.hooks | Add-Member -NotePropertyName $event -NotePropertyValue $existing -Force
        } elseif ($json.hooks.PSObject.Properties.Name -contains $event) {
            $json.hooks.PSObject.Properties.Remove($event)
        }
    }
    if (@($json.hooks.PSObject.Properties).Count -eq 0) { $json.PSObject.Properties.Remove('hooks') }
    $dir = Split-Path $CLAUDE_SETTINGS -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($CLAUDE_SETTINGS, ($json | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding $false))  # no BOM
    return $true
}

# The shutdown voice also means "your turn": Stop (answer finished) and PermissionRequest (Claude stopped on a
# question, a plan to approve or a permission dialog; Stop does not fire there). No matcher on purpose: one that
# names ExitPlanMode makes Claude Code turn off the /plan sidebar.
$claudeMap = @{
    "SessionStart"      = @{ cmd = "$CLAUDE_HOOK_DIR\startup.bat" }
    "UserPromptSubmit"  = @{ cmd = "$CLAUDE_HOOK_DIR\send.bat" }
    "Stop"              = @{ cmd = "$CLAUDE_HOOK_DIR\shutdown.bat" }
    "PermissionRequest" = @{ cmd = "$CLAUDE_HOOK_DIR\shutdown.bat" }
}
# Barony gnome: one script for 3 events
$gnomeMap = @{
    "MessageDisplay" = @{ cmd = "$CLAUDE_HOOK_DIR\gnome.bat" }
    "PostToolUse"    = @{ cmd = "$CLAUDE_HOOK_DIR\gnome.bat"; matcher = "Write|Edit|MultiEdit" }
    "PreCompact"     = @{ cmd = "$CLAUDE_HOOK_DIR\gnome.bat" }
}

# ---------------------------------------------------------------------------
# Cursor hooks.json merge — preserves existing user hooks
#   Map: @{ "<hookName>" = "C:\path\hook.bat" }
# Deletes the file on remove if nothing but our hooks was in it.
# ---------------------------------------------------------------------------
function Merge-CursorHooks {
    param([string]$Mode, [hashtable]$Map)
    if (Test-Path $CURSOR_HOOKS_FILE) {
        try { $json = Get-Content $CURSOR_HOOKS_FILE -Raw | ConvertFrom-Json -ErrorAction Stop }
        catch { return $false }
    } else { $json = [PSCustomObject]@{} }
    if (-not ($json.PSObject.Properties.Name -contains 'hooks') -or $null -eq $json.hooks) {
        $json | Add-Member -NotePropertyName hooks -NotePropertyValue ([PSCustomObject]@{}) -Force
    }
    foreach ($event in $Map.Keys) {
        $cmd = $Map[$event]
        $existing = @()
        if (($json.hooks.PSObject.Properties.Name -contains $event) -and $json.hooks.$event) {
            $existing = @($json.hooks.$event | Where-Object { $_.command -ne $cmd })
        }
        if ($Mode -eq 'add') {
            $existing = @($existing) + [PSCustomObject]@{ command = $cmd }
        }
        if ($existing.Count -gt 0) {
            $json.hooks | Add-Member -NotePropertyName $event -NotePropertyValue $existing -Force
        } elseif ($json.hooks.PSObject.Properties.Name -contains $event) {
            $json.hooks.PSObject.Properties.Remove($event)
        }
    }
    $otherKeys = @($json.PSObject.Properties.Name | Where-Object { $_ -ne 'version' -and $_ -ne 'hooks' })
    if (@($json.hooks.PSObject.Properties).Count -eq 0 -and $otherKeys.Count -eq 0) {
        Remove-Item -Force $CURSOR_HOOKS_FILE -ErrorAction SilentlyContinue
        return $true
    }
    if (-not ($json.PSObject.Properties.Name -contains 'version')) {
        $json | Add-Member -NotePropertyName version -NotePropertyValue 1 -Force
    }
    $dir = Split-Path $CURSOR_HOOKS_FILE -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($CURSOR_HOOKS_FILE, ($json | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding $false))  # no BOM
    return $true
}

# Cursor hooks.json: send + agent finished, and the same gnome script on Cursor's equivalent events.
# stop uses the very command Claude's Stop uses: Cursor also imports ~/.claude/settings.json and dedupes by command.
$cursorBaseMap = @{
    "beforeSubmitPrompt" = "$CURSOR_HOOKS_DIR\play-send-sound.bat"
    "stop"               = "$CLAUDE_HOOK_DIR\shutdown.bat"
}
$cursorGnomeMap = @{
    "afterAgentResponse" = "$CLAUDE_HOOK_DIR\gnome.bat"
    "afterFileEdit"      = "$CLAUDE_HOOK_DIR\gnome.bat"
    "preCompact"         = "$CLAUDE_HOOK_DIR\gnome.bat"
}

# ---------------------------------------------------------------------------
# Uninstall
# ---------------------------------------------------------------------------
if ($DO_UNINSTALL) {
    Write-Host "Uninstalling WC3 Editor Sounds..." -ForegroundColor Yellow
    Remove-Item -Recurse -Force $CONFIG_DIR -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force "$env:LOCALAPPDATA\CursorStartupSound" -ErrorAction SilentlyContinue  # legacy v1
    Remove-Item -Force "$CURSOR_HOOKS_DIR\play-send-sound.ps1" -ErrorAction SilentlyContinue
    Remove-Item -Force "$CURSOR_HOOKS_DIR\play-send-sound.bat" -ErrorAction SilentlyContinue
    Remove-Item "$env:USERPROFILE\Desktop\Cursor (with sound).lnk" -ErrorAction SilentlyContinue
    if (Test-Path $CURSOR_HOOKS_FILE) {
        if ((Merge-CursorHooks -Mode 'remove' -Map $cursorBaseMap) -and (Merge-CursorHooks -Mode 'remove' -Map $cursorGnomeMap)) {
            Write-Host "  Removed Cursor hooks from hooks.json"
        } else {
            Write-Host "  Note: edit ~/.cursor/hooks.json to remove the wc3-sounds hooks" -ForegroundColor Yellow
        }
    }
    if (Test-Path $CLAUDE_SETTINGS) {
        if ((Merge-ClaudeHooks -Mode 'remove' -Map $claudeMap) -and (Merge-ClaudeHooks -Mode 'remove' -Map $gnomeMap)) {
            Write-Host "  Removed Claude Code hooks from settings.json"
        } else {
            Write-Host "  Note: edit ~/.claude/settings.json to remove the wc3-sounds hooks" -ForegroundColor Yellow
        }
    }
    if (Get-Command code -ErrorAction SilentlyContinue) {
        & code --uninstall-extension johnholz.wc3-sounds 2>$null | Out-Null
    }
    Remove-Item -Force $COPILOT_HOOKS_FILE -ErrorAction SilentlyContinue
    $copilotDir = Split-Path $COPILOT_HOOKS_FILE -Parent
    if ((Test-Path $copilotDir) -and -not (Get-ChildItem $copilotDir -Force)) { Remove-Item $copilotDir -Force -ErrorAction SilentlyContinue }
    Write-Host "Done!" -ForegroundColor Green
    exit 0
}

# ---------------------------------------------------------------------------
# Theme resolution
# ---------------------------------------------------------------------------
if (-not $THEME) {
    Write-Host "Choose a sound theme:"
    Write-Host "  1) human (Peasant)"
    Write-Host "  2) orc   (Peon)"
    $choice = Read-Host "Theme [1]"
    if ($choice -eq "2" -or $choice -eq "orc") { $THEME = "orc" } else { $THEME = "human" }
}
if ($THEME -ne "human" -and $THEME -ne "orc") {
    Write-Host "Invalid theme '$THEME' (use human or orc)" -ForegroundColor Red; exit 1
}

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------
$ACTION = "Installing"
if (Test-Path $CONFIG_FILE) { $ACTION = "Updating ($(Get-Content $CONFIG_FILE) -> $VERSION)" }

Write-Host "=== WC3 Editor Sounds v$VERSION ===" -ForegroundColor Cyan
Write-Host "$ACTION for Windows, theme: $THEME"
Write-Host ""

New-Item -ItemType Directory -Force -Path $SOUNDS_DIR, $CLAUDE_HOOK_DIR, $CURSOR_HOOKS_DIR | Out-Null

# --- 1. Sounds -------------------------------------------------------------
Write-Host "[1/5] Downloading $THEME sounds..."
foreach ($name in @("startup", "send", "shutdown")) {
    Invoke-WebRequest -Uri "$REPO_URL/sounds/wc3/$THEME/$name.wav" -OutFile "$SOUNDS_DIR\$name.wav"
}
Remove-Item -Recurse -Force "$SOUNDS_DIR\gnome" -ErrorAction SilentlyContinue
if ($GNOME) {
    Write-Host "      + Barony gnome ($GNOME_CLIPS clips)..."
    New-Item -ItemType Directory -Force -Path "$SOUNDS_DIR\gnome" | Out-Null
    foreach ($i in 1..$GNOME_CLIPS) {
        Invoke-WebRequest -Uri "$REPO_URL/sounds/gnome/gnome$i.wav" -OutFile "$SOUNDS_DIR\gnome\gnome$i.wav"
    }
}

# --- 2. Cursor wrapper -----------------------------------------------------
Write-Host "[2/5] Configuring Cursor wrapper..."
$wrapperPath = "$CONFIG_DIR\cursor-with-sound.bat"
@"
@echo off
start /b powershell -NoProfile -WindowStyle Hidden -Command "(New-Object Media.SoundPlayer '$SOUNDS_DIR\startup.wav').PlaySync()"
"$CURSOR_PATH" %*
powershell -NoProfile -WindowStyle Hidden -Command "(New-Object Media.SoundPlayer '$SOUNDS_DIR\shutdown.wav').PlaySync()"
"@ | Set-Content -Path $wrapperPath -Encoding ASCII

# --- 3. Cursor hooks (send + agent finished + gnome) -----------------------
Write-Host "[3/5] Configuring Cursor hooks..."
$hookPs1 = "$CURSOR_HOOKS_DIR\play-send-sound.ps1"
@"
`$null = `$input | Out-Null  # drain stdin (required by Cursor)
(New-Object Media.SoundPlayer "$SOUNDS_DIR\send.wav").Play()
Write-Output '{"continue": true}'
"@ | Set-Content -Path $hookPs1 -Encoding UTF8
$hookBat = "$CURSOR_HOOKS_DIR\play-send-sound.bat"
@"
@echo off
powershell -NoProfile -WindowStyle Hidden -File "$hookPs1"
"@ | Set-Content -Path $hookBat -Encoding ASCII

if (Merge-CursorHooks -Mode 'add' -Map $cursorBaseMap) {
    Write-Host "  Cursor send + agent-finished hooks installed (beforeSubmitPrompt / stop)"
    if ($GNOME) {
        if (Merge-CursorHooks -Mode 'add' -Map $cursorGnomeMap) { Write-Host "  Barony gnome hooks installed (afterAgentResponse / afterFileEdit / preCompact)" }
    } else {
        if (Merge-CursorHooks -Mode 'remove' -Map $cursorGnomeMap) { Write-Host "  Barony gnome hooks removed (--no-gnome)" }
    }
} else {
    Write-Host "  Note: could not update ~/.cursor/hooks.json (not valid JSON). Add these hooks manually:" -ForegroundColor Yellow
    Write-Host "    beforeSubmitPrompt -> $hookBat"
    Write-Host "    stop -> $CLAUDE_HOOK_DIR\shutdown.bat"
    if ($GNOME) { Write-Host "    afterAgentResponse, afterFileEdit, preCompact -> $CLAUDE_HOOK_DIR\gnome.bat" }
}

# --- 4. Claude Code hooks --------------------------------------------------
Write-Host "[4/5] Configuring Claude Code hooks..."
foreach ($evt in @("startup", "send", "shutdown")) {
    $ps1 = "$CLAUDE_HOOK_DIR\$evt.ps1"
    @"
`$null = `$input | Out-Null  # drain stdin
(New-Object Media.SoundPlayer "$SOUNDS_DIR\$evt.wav").Play()
"@ | Set-Content -Path $ps1 -Encoding UTF8
    @"
@echo off
powershell -NoProfile -WindowStyle Hidden -File "$ps1"
"@ | Set-Content -Path "$CLAUDE_HOOK_DIR\$evt.bat" -Encoding ASCII
}

# Barony gnome: ONE script for every editor, plays a random clip.
#   Claude Code : MessageDisplay (final flush) / PostToolUse (memory, plan, CLAUDE.md) / PreCompact
#   Cursor      : afterAgentResponse / afterFileEdit (rules, plans, AGENTS.md, CLAUDE.md) / preCompact
#   VS Code     : Copilot agent hooks (~/.copilot/hooks/wc3-sounds.json) -> PostToolUse (every tool: no
#                 per-message event there, and VS Code ignores matchers) / PreCompact
$gnomePs1 = "$CLAUDE_HOOK_DIR\gnome.ps1"
if ($GNOME) {
    @"
# wc3-sounds: Barony gnome - random squeak when the agent finishes a step, edits its instructions, or compacts
`$in = [string](`$input | Out-String)
`$event = if (`$in -cmatch '"hook_event_name":\s*"([A-Za-z]+)"') { `$Matches[1] } else { '' }
# Every editor parses our stdout as JSON - except Claude Code's MessageDisplay, where stdout replaces the text on screen
if (`$event -ne 'MessageDisplay') { Write-Output '{}' }
switch (`$event) {
    'MessageDisplay' {
        # Claude Code: fires per batch of streamed lines; only the last flush (final:true) counts -> one gnome per message
        if (`$in -cnotmatch '"final":\s*true') { exit 0 }
    }
    'PostToolUse' {
        if (`$in -cmatch '"tool_name":\s*"(Write|Edit|MultiEdit|NotebookEdit|mcp__[^"]*)"') {
            # Claude Code (builtin file tools, or an MCP tool its Write|Edit matcher let through): only memory / plan / CLAUDE.md writes
            # (paths arrive JSON-escaped: \\ or /)
            if (`$in -cnotmatch '"file_path":\s*"[^"]*([\\/]+\.claude[\\/]+projects[\\/]+[^"]*[\\/]+memory[\\/]+|[\\/]+\.claude[\\/]+plans[\\/]+|[\\/]+CLAUDE(\.local)?\.md")') { exit 0 }
        }   # otherwise VS Code (camelCase tool names, no per-message event): every tool call is a step
    }
    'afterFileEdit' {
        # Cursor: only rules / plans / agent instructions
        if (`$in -cnotmatch '"file_path":\s*"[^"]*([\\/]+\.cursor[\\/]+rules[\\/]+|[\\/]+\.cursor[\\/]+plans[\\/]+|[\\/]+\.cursorrules"|[\\/]+AGENTS\.md"|[\\/]+CLAUDE(\.local)?\.md")') { exit 0 }
    }
    'afterAgentResponse' { }   # Cursor: message done -> always squeak
    'preCompact'         { }   # compaction (Cursor)
    'PreCompact'         { }   # compaction (Claude Code / VS Code)
    default              { exit 0 }   # unknown event, empty or malformed input: stay quiet
}
# cooldown: 3 s > longest clip (2 s), so two gnomes never overlap
# (WC3-voices-outrank-gnome priority is Linux/macOS only for now: these hooks cannot track playback)
`$stamp = "$CONFIG_DIR\gnome.stamp"
if ((Test-Path `$stamp) -and (((Get-Date) - (Get-Item `$stamp).LastWriteTime).TotalSeconds -lt 3)) { exit 0 }
Set-Content -Path `$stamp -Value (Get-Date -Format o)
`$n = Get-Random -Minimum 1 -Maximum $($GNOME_CLIPS + 1)
(New-Object Media.SoundPlayer "$SOUNDS_DIR\gnome\gnome`$n.wav").Play()
"@ | Set-Content -Path $gnomePs1 -Encoding UTF8
    @"
@echo off
powershell -NoProfile -WindowStyle Hidden -File "$gnomePs1"
"@ | Set-Content -Path "$CLAUDE_HOOK_DIR\gnome.bat" -Encoding ASCII
} else {
    Remove-Item -Force $gnomePs1, "$CLAUDE_HOOK_DIR\gnome.bat" -ErrorAction SilentlyContinue
}

if (Merge-ClaudeHooks -Mode 'add' -Map $claudeMap) {
    Write-Host "  Claude Code hooks installed (SessionStart / UserPromptSubmit / Stop / PermissionRequest)"
    if ($GNOME) {
        if (Merge-ClaudeHooks -Mode 'add' -Map $gnomeMap) { Write-Host "  Barony gnome hooks installed (MessageDisplay / PostToolUse / PreCompact)" }
    } else {
        if (Merge-ClaudeHooks -Mode 'remove' -Map $gnomeMap) { Write-Host "  Barony gnome hooks removed (--no-gnome)" }
    }
} else {
    Write-Host "  Note: settings.json unparseable; add the wc3-sounds .bat hooks manually." -ForegroundColor Yellow
}

# --- 5. VS Code: Copilot agent hooks (send / "job's done" / gnome) + extension (startup/shutdown) ---
Write-Host "[5/5] Configuring VS Code..."
# VS Code reads Copilot-format hook files from ~/.copilot/hooks/*.json by default (Claude-format files only
# behind chat.useClaudeHooks, which we don't touch). We own this file, so no merge is needed. No SessionStart:
# the extension already plays the startup voice, and it would overlap the send voice on the first prompt.
# VS Code ignores matchers, so PostToolUse -> gnome fires on every tool call (it has no per-message event).
$copilotHooks = [ordered]@{
    "UserPromptSubmit" = @([PSCustomObject]@{ type = 'command'; command = "$CLAUDE_HOOK_DIR\send.bat" })
}
if ($GNOME) {
    $copilotHooks["PostToolUse"] = @([PSCustomObject]@{ type = 'command'; command = "$CLAUDE_HOOK_DIR\gnome.bat" })
    $copilotHooks["PreCompact"]  = @([PSCustomObject]@{ type = 'command'; command = "$CLAUDE_HOOK_DIR\gnome.bat" })
}
$copilotHooks["Stop"] = @([PSCustomObject]@{ type = 'command'; command = "$CLAUDE_HOOK_DIR\shutdown.bat" })
New-Item -ItemType Directory -Force -Path (Split-Path $COPILOT_HOOKS_FILE -Parent) | Out-Null
[IO.File]::WriteAllText($COPILOT_HOOKS_FILE, ([PSCustomObject]@{ hooks = [PSCustomObject]$copilotHooks } | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))  # no BOM
$gnomeNote = if ($GNOME) { ", gnome" } else { "" }
Write-Host "  Copilot agent hooks written to ~/.copilot/hooks/wc3-sounds.json (send, job's done$gnomeNote)"
if (Get-Command code -ErrorAction SilentlyContinue) {
    $vsix = "$env:TEMP\wc3-sounds-$EXT_VERSION.vsix"
    try {
        Invoke-WebRequest -Uri "$REPO_URL/extension/wc3-sounds-$EXT_VERSION.vsix" -OutFile $vsix -ErrorAction Stop
        & code --install-extension $vsix --force 2>$null | Out-Null
        Write-Host "  VS Code extension installed."
        # best-effort: set theme in VS Code user settings
        $vscodeSettings = "$env:APPDATA\Code\User\settings.json"
        if (Test-Path (Split-Path $vscodeSettings -Parent)) {
            try {
                if (Test-Path $vscodeSettings) { $s = Get-Content $vscodeSettings -Raw | ConvertFrom-Json } else { $s = [PSCustomObject]@{} }
                $s | Add-Member -NotePropertyName "wc3Sounds.theme" -NotePropertyValue $THEME -Force
                [IO.File]::WriteAllText($vscodeSettings, ($s | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding $false))  # no BOM
            } catch { }
        }
    } catch {
        Write-Host "  VS Code extension .vsix not available yet (will be on the GitHub release)."
    }
} else {
    Write-Host "  VS Code ('code' CLI) not found; skipping. Install the .vsix manually if you use VS Code."
}

# Save state
Set-Content -Path $CONFIG_FILE -Value $VERSION
Set-Content -Path $THEME_FILE  -Value $THEME

# Desktop shortcut for Cursor wrapper
if (Test-Path $CURSOR_PATH) {
    $WshShell = New-Object -ComObject WScript.Shell
    $Shortcut = $WshShell.CreateShortcut("$env:USERPROFILE\Desktop\Cursor (with sound).lnk")
    $Shortcut.TargetPath = $wrapperPath
    $Shortcut.IconLocation = $CURSOR_PATH
    $Shortcut.Save()
}

Write-Host ""
Write-Host "Done! Theme '$THEME' configured for:" -ForegroundColor Green
Write-Host "  - Cursor      : startup, shutdown (wrapper) + send, agent finished (hooks)"
if ($GNOME) { Write-Host "                  + Barony gnome: each agent message, rules/plans/AGENTS.md edits, compact (random clip)" }
Write-Host "  - Claude Code : startup, send, answer finished / waiting for you (hooks)"
if ($GNOME) { Write-Host "                  + Barony gnome: progress text, memory, plan, CLAUDE.md, compact (random clip)" }
Write-Host "  - VS Code     : startup, shutdown (extension, if 'code' present)"
$vsExtra = if ($GNOME) { ", gnome (every tool call, compact)" } else { "" }
Write-Host "                  + send, job's done$vsExtra via Copilot agent hooks (Preview)"
Write-Host ""
Write-Host "Restart your editors to activate hooks."
Write-Host "Commands:" -ForegroundColor Cyan
Write-Host "  Switch theme: & ([scriptblock]::Create((irm $REPO_URL/install.ps1))) --theme orc"
Write-Host "  No gnome:     & ([scriptblock]::Create((irm $REPO_URL/install.ps1))) --no-gnome"
Write-Host "  Uninstall:    & ([scriptblock]::Create((irm $REPO_URL/install.ps1))) --uninstall"
