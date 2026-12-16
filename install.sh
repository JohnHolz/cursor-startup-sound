#!/bin/bash
# WC3 Editor Sounds - Cross-platform installer (Linux/macOS)
# Plays game voices in Cursor, VS Code and Claude Code. One sound pack = one folder in sounds/ = one flag.
# Adding a pack needs NO change here: see RULES.md.
# https://github.com/JohnHolz/cursor-startup-sound
set -e

VERSION="2.5.0"
EXT_VERSION="2.0.0"   # VS Code extension (.vsix) version; bumped separately when extension/ changes
REPO_URL="${WC3_REPO_URL:-https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main}"
DEFAULT_PACKS="wc3 gnome"   # with only --theme, and for installs older than the packs file
THEME_PACK="wc3"            # the pack --theme belongs to; the VS Code extension carries the same voices

# ---------------------------------------------------------------------------
# Args
# ---------------------------------------------------------------------------
THEME="${WC3_THEME:-}"
PACKS=""                    # packs asked for by flag
NO_GNOME=0
[ "${WC3_GNOME:-1}" = "0" ] && NO_GNOME=1
DO_UNINSTALL=0

die() { echo "$1" >&2; exit 1; }
has_word() { case " $1 " in *" $2 "*) return 0 ;; esac; return 1; }   # has_word "<list>" <word>

while [ $# -gt 0 ]; do
    case "$1" in
        --uninstall|-u) DO_UNINSTALL=1 ;;
        --theme)        THEME="${2:-}"; [ $# -gt 1 ] && shift ;;
        --theme=*)      THEME="${1#*=}" ;;
        --no-gnome)     NO_GNOME=1 ;;
        --help|-h)
            echo "WC3 Editor Sounds installer v$VERSION"
            echo ""
            echo "Usage: install.sh [--<pack> ...] [--theme human|orc] [--uninstall]"
            echo ""
            echo "  --<pack>            Install this sound pack; repeat for more (--wc3 --gnome ...). Exactly the packs you"
            echo "                      name are installed. Without any: the ones you already have, or it asks."
            echo "                      All packs: https://github.com/JohnHolz/cursor-startup-sound/tree/main/sounds"
            echo "  --theme human|orc   Voice of the wc3 pack (default: human), which it also selects. Or set WC3_THEME."
            echo "  --no-gnome          Leave the gnome out. Or WC3_GNOME=0."
            echo "  --uninstall, -u     Remove everything this installer created."
            exit 0 ;;
        --*)
            [[ "${1#--}" =~ ^[a-z0-9]+$ ]] || die "Unknown option: $1"
            has_word "$PACKS" "${1#--}" || PACKS="$PACKS ${1#--}" ;;
        *) die "Unknown option: $1" ;;
    esac
    shift
done

# Detect OS
OS="$(uname -s)"
case "$OS" in
    Linux*)  PLATFORM="linux";;
    Darwin*) PLATFORM="macos";;
    *)       die "Unsupported OS: $OS";;
esac

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
BIN_DIR="$HOME/.local/bin"
CONFIG_DIR="$HOME/.config/wc3-sounds"
CURSOR_HOOKS_FILE="$HOME/.cursor/hooks.json"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"
HOOK_DIR="$CONFIG_DIR/claude-hooks"
PLAY="$HOOK_DIR/play.sh"                                    # the one hook script, shared by every editor
LEGACY_SEND="$HOME/.cursor/hooks/play-send-sound.sh"        # Cursor send hook up to v2.3
COPILOT_HOOKS_FILE="$HOME/.copilot/hooks/wc3-sounds.json"   # VS Code Copilot agent hooks (a file we own)

if [ "$PLATFORM" = "linux" ]; then
    SOUNDS_DIR="$HOME/.local/share/wc3-sounds"
    APPS_DIR="$HOME/.local/share/applications"
else
    SOUNDS_DIR="$HOME/Library/Application Support/wc3-sounds"
fi

# ---------------------------------------------------------------------------
# Moments: what a pack can give a sound to, and the editor events each one needs.
# Only the events of the moments the installed packs use are registered.
# ---------------------------------------------------------------------------
MOMENTS="startup shutdown send done waiting subagent pr error message memory compact"
# moment   editor  event [matcher]
#   waiting   : no matcher on purpose. One that names ExitPlanMode makes Claude Code turn off the /plan sidebar.
#   startup   : not on vscode (the extension plays it) nor cursor (the wrapper does). shutdown: wrapper and extension.
#   message   : VS Code has no per-message event, so there it is every tool call. VS Code ignores matchers.
#   StopFailure runs instead of Stop when an API error ends the answer.
EVENTS='
startup    claude  SessionStart
send       claude  UserPromptSubmit
send       cursor  beforeSubmitPrompt
send       vscode  UserPromptSubmit
done       claude  Stop
done       claude  StopFailure
done       cursor  stop
done       vscode  Stop
waiting    claude  PermissionRequest
subagent   claude  PreToolUse Agent|Task|SendMessage
subagent   cursor  subagentStart
pr         claude  PostToolUse Bash|mcp__.*pull_request.*
pr         cursor  afterShellExecution
error      claude  PostToolUseFailure
error      claude  StopFailure
error      cursor  stop
message    claude  MessageDisplay
message    cursor  afterAgentResponse
message    vscode  PostToolUse
memory     claude  PostToolUse Write|Edit|MultiEdit
memory     cursor  afterFileEdit
compact    claude  PreCompact
compact    cursor  preCompact
compact    vscode  PreCompact
'
# events_for claude|cursor|vscode -> "Event[ matcher]" lines, each once, for the moments that have a sound
events_for() {
    local moment editor event matcher
    printf '%s\n' "$EVENTS" | while read -r moment editor event matcher; do
        if [ "$editor" = "$1" ] && [ -s "$CONFIG_DIR/moments/$moment" ]; then echo "$event${matcher:+ $matcher}"; fi
    done | sort -u
}

# ---------------------------------------------------------------------------
# Hook files: make our hooks in an editor's JSON file exactly "$events", leave everything else as it is.
#   sync_hooks claude|cursor <file> "<events_for lines>"      (no events: remove ours)
# Ours = any command inside $HOOK_DIR (this version's or an older one's) or $LEGACY_SEND. Only our command is
# dropped from an entry: the user may have put their own hooks beside it.
# Returns non-zero if there is no python3/jq or the file is not valid JSON, so the caller can print manual steps.
# ---------------------------------------------------------------------------
sync_hooks() {
    local editor="$1" file="$2" events="$3"
    [ -f "$file" ] || [ -n "$events" ] || return 0

    if command -v python3 >/dev/null 2>&1; then
        python3 - "$editor" "$file" "$events" "$PLAY" "$HOOK_DIR/" "$LEGACY_SEND" <<'PYEOF'
import json, os, sys
editor, path, events, play, hook_dir, legacy = sys.argv[1:]
try:
    with open(path) as f:
        data = json.load(f)
except FileNotFoundError:
    data = {}
except Exception:
    sys.exit(3)  # unparseable -> caller prints manual steps
if not isinstance(data, dict):
    sys.exit(3)
before = json.dumps(data)

hooks = data.get("hooks") if isinstance(data.get("hooks"), dict) else {}

def ours(h):
    cmd = h.get("command") if isinstance(h, dict) else None
    return isinstance(cmd, str) and (cmd.startswith(hook_dir) or cmd == legacy)

def without_ours(entries):
    for e in entries:
        if editor == "cursor":                      # entry = {"command": ...}
            if not ours(e):
                yield e
            continue
        inner = e.get("hooks") if isinstance(e, dict) else None    # entry = {"matcher"?, "hooks": [{"command"}]}
        if not isinstance(inner, list) or not any(map(ours, inner)):
            yield e
        elif not all(map(ours, inner)):
            yield {**e, "hooks": [h for h in inner if not ours(h)]}

for event in list(hooks):
    if isinstance(hooks[event], list) and hooks[event]:
        hooks[event] = list(without_ours(hooks[event]))
        if not hooks[event]:
            del hooks[event]

for line in events.splitlines():
    event, _, matcher = line.partition(" ")
    entry = {"command": play} if editor == "cursor" else {"hooks": [{"type": "command", "command": play}]}
    if matcher:
        entry = {"matcher": matcher, **entry}
    hooks.setdefault(event, []).append(entry)

if editor == "cursor":
    if not hooks and set(data) <= {"version", "hooks"}:     # nothing but our hooks was in it
        if os.path.exists(path):
            os.remove(path)
        sys.exit(0)
    data.setdefault("version", 1)
if hooks or editor == "cursor":
    data["hooks"] = hooks
else:
    data.pop("hooks", None)

if json.dumps(data) != before:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
PYEOF
        return $?
    elif command -v jq >/dev/null 2>&1; then
        local out
        out="$( { [ -f "$file" ] && cat "$file" || echo '{}'; } | jq --arg editor "$editor" --arg events "$events" \
                --arg play "$PLAY" --arg dir "$HOOK_DIR/" --arg legacy "$LEGACY_SEND" '
          def ours: (.command? // "") | type == "string" and (startswith($dir) or . == $legacy);
          def without_ours:
            if $editor == "cursor" then map(select(ours | not))
            else map(if any(.hooks[]?; ours) then .hooks |= map(select(ours | not)) | select(.hooks | length > 0) else . end)
            end;
          if type != "object" then error("not an object") else . end |
          .hooks = ((.hooks // {}) | with_entries(
            if (.value | type) == "array" and (.value | length) > 0
            then .value |= without_ours | select(.value | length > 0) else . end)) |
          reduce ($events | split("\n")[] | select(length > 0)) as $line (.;
            ($line | split(" ")) as $w |
            (if $editor == "cursor" then {command: $play} else {hooks: [{type: "command", command: $play}]} end) as $e |
            .hooks[$w[0]] += [ (if $w[1] then {matcher: ($w[1:] | join(" "))} else {} end) + $e ]) |
          if $editor == "cursor" then
            (if .hooks == {} and ((keys - ["version", "hooks"]) | length) == 0 then empty else .version //= 1 end)
          elif .hooks == {} then del(.hooks) else . end
        ' 2>/dev/null)" || return 3   # unparseable -> caller prints manual steps
        if [ -z "$out" ]; then
            rm -f "$file"   # nothing but our hooks was in it
        else
            mkdir -p "$(dirname "$file")"
            printf '%s\n' "$out" > "$file"
        fi
        return 0
    fi
    return 1  # no merger available
}

# manual_steps <file> "<events_for lines>": what to tell the user when sync_hooks could not do it
manual_steps() {
    local event matcher
    echo "  Note: could not update $1 (needs python3 or jq, and a valid JSON file). Add these under \"hooks\":"
    printf '%s\n' "$2" | while read -r event matcher; do
        if [ -n "$event" ]; then echo "    $event${matcher:+ (matcher \"$matcher\")} -> $PLAY"; fi
    done
}

# ---------------------------------------------------------------------------
# Uninstall
# ---------------------------------------------------------------------------
if [ "$DO_UNINSTALL" = "1" ]; then
    echo "Uninstalling WC3 Editor Sounds..."
    # Sounds (new + legacy v1 locations)
    rm -rf "$SOUNDS_DIR"
    rm -f "$HOME/.local/share/sounds/cursor-startup.wav" \
          "$HOME/.local/share/sounds/cursor-shutdown.wav" \
          "$HOME/.local/share/sounds/cursor-send.wav" 2>/dev/null || true
    rm -f "$HOME/Library/Sounds/cursor-startup.wav" \
          "$HOME/Library/Sounds/cursor-shutdown.wav" \
          "$HOME/Library/Sounds/cursor-send.wav" 2>/dev/null || true
    # Hooks
    LEFT_HOOKS=0
    for e in cursor claude; do
        [ "$e" = cursor ] && f="$CURSOR_HOOKS_FILE" || f="$CLAUDE_SETTINGS"
        [ -f "$f" ] || continue
        if sync_hooks "$e" "$f" ""; then
            echo "  Removed our hooks from $f"
        else
            LEFT_HOOKS=1
            echo "  Note: edit $f to remove the wc3-sounds hooks (needs python3 or jq, and a valid JSON file)"
        fi
    done
    # Cursor wrapper
    rm -f "$BIN_DIR/cursor-with-sound"
    if [ "$PLATFORM" = "linux" ]; then
        rm -f "$APPS_DIR/cursor.desktop"
    else
        rm -rf "$HOME/Applications/Cursor with Sound.app"
    fi
    # VS Code extension + Copilot hook file
    if command -v code >/dev/null 2>&1; then
        code --uninstall-extension johnholz.wc3-sounds >/dev/null 2>&1 || true
    fi
    rm -f "$COPILOT_HOOKS_FILE"
    rmdir "$(dirname "$COPILOT_HOOKS_FILE")" 2>/dev/null || true
    if [ "$LEFT_HOOKS" = "1" ]; then
        # An editor still calls the hook scripts: keep them (silent without sounds) so its hooks don't fail
        find "$CONFIG_DIR" -mindepth 1 -maxdepth 1 ! -name "$(basename "$HOOK_DIR")" -exec rm -rf {} + 2>/dev/null || true
    else
        rm -f "$LEGACY_SEND"
        rm -rf "$CONFIG_DIR"
    fi
    echo "Done!"
    exit 0
fi

# ---------------------------------------------------------------------------
# Which packs, which theme
# ---------------------------------------------------------------------------
STAGE="$(mktemp -d)"   # everything is downloaded here first
trap 'rm -rf "$STAGE"' EXIT
fetch() { curl -fsSL --connect-timeout 10 --max-time 60 "$1" -o "$2" 2>/dev/null; }

# Is there a person at a terminal to answer? Also with curl | bash, where stdin is the script: ask on /dev/tty.
can_ask() { [ -t 1 ] && ( : < /dev/tty ) 2>/dev/null; }

# First install and nothing chosen: the sounds are a matter of taste, so there is no default. Ask, or without a
# terminal (a script, an AI agent) print the questions and install nothing.
choose_packs() {
    local p title voices="" list="" n=0 answer a
    fetch "$REPO_URL/sounds/packs.txt" "$STAGE/packs.txt" || die "Could not download the list of sound packs. Nothing was changed."
    for p in $(tr -d '\r' < "$STAGE/packs.txt"); do
        [ "$p" = "gnome" ] && continue   # asked on its own: it goes with any voice
        fetch "$REPO_URL/sounds/$p/pack.txt" "$STAGE/pack.txt" || die "Could not download sounds/$p/pack.txt. Nothing was changed."
        title="$(tr -d '\r' < "$STAGE/pack.txt" | sed -n 's/^title  *//p')"
        n=$((n + 1)); voices="${voices:+$voices }$p"
        list="$list$(printf '     %d) %-10s %s' "$n" "--$p" "$title")
"
    done
    if ! can_ask; then
        echo "Nothing was installed: the sounds have not been chosen yet. These are questions for the person who will hear them:"
        echo ""
        echo "  1. Which voices? One or more:"
        printf '%s' "$list"
        echo "  2. With the Barony gnome, squeaking while the AI works, or without it?"
        echo "     With: --gnome"
        echo "  3. If --wc3: the Peon or the Peasant?"
        echo "     --theme orc (Peon), --theme human (Peasant)"
        echo ""
        echo "Then run this installer again with the flags of their answers."
        exit 1
    fi
    echo "Which voices do you want?"
    printf '%s' "$list"
    printf 'One or more numbers, or 0 for none [1]: '
    read -r answer < /dev/tty
    for a in $(echo "${answer:-1}" | tr ',' ' ' | tr -cd '0-9 '); do
        n=0
        for p in $voices; do n=$((n + 1)); if [ "$n" = "$a" ]; then PACKS="$PACKS $p"; fi; done
    done
    printf 'With the Barony gnome, squeaking while the AI works? [Y/n]: '
    read -r answer < /dev/tty
    case "$answer" in [nN]*) ;; *) PACKS="$PACKS gnome" ;; esac
    [ -n "$PACKS" ] || die "No sound pack chosen. Nothing was installed."
}
if [ -z "$PACKS$THEME" ] && [ "$NO_GNOME" = "0" ] && [ ! -f "$CONFIG_DIR/version" ]; then choose_packs; fi

if [ -z "$PACKS" ]; then
    PACKS="$(cat "$CONFIG_DIR/packs" 2>/dev/null || true)"
    if [ -z "$PACKS" ]; then
        PACKS="$DEFAULT_PACKS"
        # before v2.4 there was no packs file: without its gnome.sh, the gnome had been left out
        if [ -f "$CONFIG_DIR/version" ] && [ ! -f "$HOOK_DIR/gnome.sh" ]; then NO_GNOME=1; fi
    fi
fi
if [ -n "$THEME" ] && ! has_word "$PACKS" "$THEME_PACK"; then PACKS="$THEME_PACK $PACKS"; fi
WANTED=""
for p in $PACKS; do
    if [ "$NO_GNOME" = "1" ] && [ "$p" = "gnome" ]; then continue; fi
    WANTED="${WANTED:+$WANTED }$p"
done
PACKS="$WANTED"
[ -n "$PACKS" ] || die "No sound pack left to install."

[ -n "$THEME" ] || THEME="$(cat "$CONFIG_DIR/theme" 2>/dev/null || true)"
if [ -z "$THEME" ]; then
    THEME="human"
    if has_word "$PACKS" "$THEME_PACK" && can_ask; then
        echo "Whose voice for --$THEME_PACK?"
        echo "     1) human (Peasant)"
        echo "     2) orc   (Peon)"
        printf 'Voice [1]: '
        read -r choice < /dev/tty
        case "$choice" in 2|orc) THEME="orc";; esac
    fi
fi
case "$THEME" in
    human|orc) ;;
    *) die "Invalid theme '$THEME' (use human or orc)" ;;
esac

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------
ACTION="Installing"
if [ -f "$CONFIG_DIR/version" ]; then
    OLD_VERSION=$(cat "$CONFIG_DIR/version")
    ACTION="Updating ($OLD_VERSION -> $VERSION)"
fi

echo "=== WC3 Editor Sounds v$VERSION ==="
echo "$ACTION for $PLATFORM, packs: $PACKS$(has_word "$PACKS" "$THEME_PACK" && echo " (theme: $THEME)")"
echo ""

# --- 1. Download the packs into a staging folder: nothing is touched until every file is here ---
echo "[1/5] Downloading sounds..."
mkdir -p "$STAGE/sounds" "$STAGE/moments"

# load_pack <name>: read sounds/<name>/pack.txt, download its clips, add them to the moments it names
load_pack() {
    local pack="$1" keys clips key clip title="$1" count=0
    mkdir -p "$STAGE/sounds/$pack"
    fetch "$REPO_URL/sounds/$pack/pack.txt" "$STAGE/pack.raw" \
        || die "Unknown option or sound pack: --$pack (could not download sounds/$pack/pack.txt). Nothing was changed."
    tr -d '\r' < "$STAGE/pack.raw" > "$STAGE/pack.txt"
    set -f
    while read -r keys clips || [ -n "$keys" ]; do
        case "$keys" in
            ''|'#'*) continue ;;
            title)   title="$clips"; continue ;;
        esac
        for clip in $clips; do
            clip="${clip//\{theme\}/$THEME}"
            [[ "$clip" =~ ^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*\.wav$ ]] || die "sounds/$pack/pack.txt: bad file name '$clip'. Nothing was changed."
            if [ ! -f "$STAGE/sounds/$pack/$clip" ]; then
                mkdir -p "$(dirname "$STAGE/sounds/$pack/$clip")"
                fetch "$REPO_URL/sounds/$pack/$clip" "$STAGE/sounds/$pack/$clip" \
                    || die "Could not download sounds/$pack/$clip. Nothing was changed."
                count=$((count + 1))
            fi
            for key in ${keys//,/ }; do
                has_word "$MOMENTS" "$key" || die "sounds/$pack/pack.txt: unknown moment '$key'. Nothing was changed."
                echo "$SOUNDS_DIR/$pack/$clip" >> "$STAGE/moments/$key"
            done
        done
    done < "$STAGE/pack.txt"
    set +f
    echo "  --$pack: $title ($count clips)"
}
for p in $PACKS; do load_pack "$p"; done

mkdir -p "$BIN_DIR" "$HOOK_DIR"
[ "$PLATFORM" = "linux" ] && mkdir -p "$APPS_DIR" || mkdir -p "$HOME/Applications"
rm -rf "$SOUNDS_DIR" "$CONFIG_DIR/moments"
mkdir -p "$SOUNDS_DIR"
cp -R "$STAGE/sounds/." "$SOUNDS_DIR/"
cp -R "$STAGE/moments" "$CONFIG_DIR/moments"

# --- 2. The player every hook calls, and the Cursor wrapper (startup/shutdown) -------------------------
echo "[2/5] Installing the player and the Cursor wrapper..."
{
    echo '#!/bin/bash'
    printf 'CONFIG_DIR=%q\n' "$CONFIG_DIR"
    cat << 'EOF'
# wc3-sounds: the one hook script of Claude Code, Cursor and VS Code. Works out which moment this is, picks a random
# clip among the installed packs that have one for it, and plays it. Moments and packs: RULES.md in the repo.
#   play.sh < hook.json    called by an editor hook; returns at once
#   play.sh <moment>       called by the Cursor wrapper; returns when the clip ends

MOMENT="${1:-}"
TURN_OVER=0   # 1 = it is the user's turn now

if [ -z "$MOMENT" ]; then
  INPUT="$(cat 2>/dev/null)"
  has() { printf '%s' "$INPUT" | grep -qE "$1"; }
  # A PR was opened: gh pr create ran and its OUTPUT has the PR's URL (the command itself may mention another PR)
  pr_opened() { # pr_opened <name of the output field>
    has 'gh pr create' || return 1
    case "$INPUT" in *"\"$1\""*) ;; *) return 1 ;; esac
    printf '%s' "${INPUT#*"\"$1\""}" | grep -qE 'github\.com/[^/" ]+/[^/" ]+/pull/[0-9]+'
  }
  EVENT="$(printf '%s' "$INPUT" | grep -oE '"hook_event_name": *"[A-Za-z]+"' | head -1 | grep -oE '[A-Za-z]+"$' | tr -d '"')"

  # Every editor parses our stdout as JSON, except on MessageDisplay, where it replaces the text on screen.
  # On PermissionRequest it could answer the dialog for the user.
  case "$EVENT" in
    MessageDisplay|PermissionRequest) ;;
    beforeSubmitPrompt) echo '{"continue": true}' ;;
    *) echo '{}' ;;
  esac

  # Claude Code and VS Code names are PascalCase, Cursor's are camelCase
  case "$EVENT" in
    SessionStart)                        MOMENT=startup ;;   # not Cursor's sessionStart: its wrapper plays startup
    UserPromptSubmit|beforeSubmitPrompt) MOMENT=send ;;
    Stop)                                MOMENT=done; TURN_OVER=1 ;;
    stop)                                MOMENT=done; TURN_OVER=1; has '"status": *"error"' && MOMENT=error ;;
    StopFailure)                         MOMENT=error; TURN_OVER=1 ;;
    PermissionRequest)                   MOMENT=waiting; TURN_OVER=1 ;;   # a question, a plan to approve, a permission
    PostToolUseFailure)                  MOMENT=error ;;
    PreToolUse)                          has '"tool_name": *"(Agent|Task|SendMessage)"' && MOMENT=subagent ;;
    subagentStart)                       MOMENT=subagent ;;
    MessageDisplay)                      has '"final": *true' && MOMENT=message ;;   # fires per batch of lines: last one only
    afterAgentResponse)                  MOMENT=message ;;
    preCompact|PreCompact)               MOMENT=compact ;;
    afterShellExecution)                 pr_opened output && MOMENT=pr ;;
    afterFileEdit)                       # Cursor: rules / plans / agent instructions
      has '"file_path": *"[^"]*(/\.cursor/rules/|/\.cursor/plans/|/\.cursorrules"|/AGENTS\.md"|/CLAUDE(\.local)?\.md")' && MOMENT=memory ;;
    PostToolUse)
      if has '"tool_name": *"Bash"'; then
        pr_opened tool_response && MOMENT=pr
      elif has '"tool_name": *"mcp__[^"]*create_pull_request"'; then
        MOMENT=pr
      elif has '"tool_name": *"([A-Z]|mcp__)'; then   # Claude Code: memory / plan / CLAUDE.md writes
        has '"file_path": *"[^"]*(/\.claude/projects/[^"]*/memory/|/\.claude/plans/|/CLAUDE(\.local)?\.md")' && MOMENT=memory
      elif has '"tool_name": *"'; then
        MOMENT=message                                # VS Code: camelCase tool names
      fi ;;
  esac
fi

clips() { [ -s "$CONFIG_DIR/moments/$1" ]; }
[ "$MOMENT" = error ] && [ "$TURN_OVER" = 1 ] && ! clips error && MOMENT=done   # still the user's turn
[ -n "$MOMENT" ] && clips "$MOMENT" || exit 0

# once_per_3s <name>: false if it was true less than 3 s ago, or if another hook is asking right now. mkdir is the
# lock (atomic everywhere; macOS has no flock).
once_per_3s() {
  local lock="$CONFIG_DIR/$1.lock" now last ok=1
  [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ] && rmdir "$lock" 2>/dev/null   # left by a killed hook
  mkdir "$lock" 2>/dev/null || return 1
  now=$(date +%s); last=$(cat "$CONFIG_DIR/$1.stamp" 2>/dev/null)
  [ "$((now - ${last:-0}))" -ge 3 ] && { echo "$now" > "$CONFIG_DIR/$1.stamp"; ok=0; }
  rmdir "$lock" 2>/dev/null
  return $ok
}

# Two ranks, by moment and never by pack. Background sounds wait for silence; a voice stops whatever is playing.
RANK=voice
NOW=$(date +%s)
[ "$TURN_OVER" = 1 ] && echo "$NOW" > "$CONFIG_DIR/turn.end"
case "$MOMENT" in
  message|memory|compact) RANK=background; once_per_3s background || exit 0 ;;
  subagent|waiting)       once_per_3s "$MOMENT" || exit 0 ;;                      # these come in bursts
  error)                  [ "$TURN_OVER" = 1 ] || once_per_3s error || exit 0 ;;  # so do failing tools; a turn ends once
esac

SND="$(sed -n "$((RANDOM % $(wc -l < "$CONFIG_DIR/moments/$MOMENT") + 1))p" "$CONFIG_DIR/moments/$MOMENT")"
TOKEN="$$.$RANDOM"
play() { afplay "$SND" 2>/dev/null || paplay "$SND" 2>/dev/null || aplay "$SND" 2>/dev/null; }   # macOS, Linux
pid_of() { cut -d' ' -f1 "$CONFIG_DIR/$1.pid" 2>/dev/null; }                                     # file: "<pid> <token>"
running() { [ -n "$1" ] && ps -ww -o command= -p "$1" 2>/dev/null | grep -qF play.sh; }          # pids get reused
stop() { local p; p="$(pid_of "$1")"; running "$p" && kill -- -"$p" 2>/dev/null; rm -f "$CONFIG_DIR/$1.pid"; }
forget() { [ "$(cut -d' ' -f2 "$CONFIG_DIR/$1.pid" 2>/dev/null)" = "$TOKEN" ] && rm -f "$CONFIG_DIR/$1.pid"; }

set -m   # each player gets its own process group, so stop() takes the audio player down with it
if [ "$RANK" = voice ]; then
  stop background; stop voice
  ( play; forget voice ) >/dev/null 2>&1 </dev/null &
  echo "$! $TOKEN" > "$CONFIG_DIR/voice.pid"
  [ -n "${1:-}" ] && wait
  exit 0
fi

PREV="$(pid_of background)"
echo "$TOKEN" > "$CONFIG_DIR/background.token"
(
  sleep 0.3   # the turn's last message and its Stop hook fire together, in any order: let Stop speak up first
  i=0
  while [ $i -lt 40 ] && { running "$(pid_of voice)" || running "$PREV"; }; do sleep 0.1; i=$((i + 1)); done
  [ "$(cat "$CONFIG_DIR/background.token" 2>/dev/null)" = "$TOKEN" ] || exit 0   # a newer one took over
  # The turn ended with this message: the voice has the last word. Compared by time because the turn goes on after a
  # question or a plan is answered, and background sounds must be back then.
  end=$(cat "$CONFIG_DIR/turn.end" 2>/dev/null)
  [ "$((NOW - ${end:-0}))" -le 1 ] && exit 0
  play; forget background
) >/dev/null 2>&1 </dev/null &
echo "$! $TOKEN" > "$CONFIG_DIR/background.pid"
exit 0
EOF
} > "$PLAY"
chmod +x "$PLAY"

if [ "$PLATFORM" = "linux" ]; then
    cat > "$BIN_DIR/cursor-with-sound" << EOF
#!/bin/bash
"$PLAY" startup &
CURSOR_BIN=""
for path in /usr/share/cursor/cursor /usr/bin/cursor /opt/cursor/cursor /opt/Cursor/cursor \\
    "\$HOME/.local/bin/cursor" "\$HOME/Applications/cursor" "\$(which cursor 2>/dev/null)"; do
    if [ -x "\$path" ] && [ "\$(realpath "\$path" 2>/dev/null)" != "\$(realpath "\$0")" ]; then
        CURSOR_BIN="\$path"; break
    fi
done
[ -z "\$CURSOR_BIN" ] && { echo "Error: Cursor not found."; exit 1; }
"\$CURSOR_BIN" "\$@"
"$PLAY" shutdown
EOF
else
    cat > "$BIN_DIR/cursor-with-sound" << EOF
#!/bin/bash
"$PLAY" startup &
CURSOR_BIN=""
for path in "/Applications/Cursor.app/Contents/MacOS/Cursor" "\$HOME/Applications/Cursor.app/Contents/MacOS/Cursor"; do
    [ -x "\$path" ] && { CURSOR_BIN="\$path"; break; }
done
[ -z "\$CURSOR_BIN" ] && { echo "Error: Cursor not found."; exit 1; }
"\$CURSOR_BIN" "\$@"
"$PLAY" shutdown
EOF
fi
chmod +x "$BIN_DIR/cursor-with-sound"

# --- 3 + 4. Cursor and Claude Code hooks ---------------------------------------------------------------
SYNCED=1
# Same command in both files on purpose: Cursor also imports ~/.claude/settings.json and dedupes by command
echo "[3/5] Configuring Cursor hooks..."
EVENTS_NOW="$(events_for cursor)"
if sync_hooks cursor "$CURSOR_HOOKS_FILE" "$EVENTS_NOW"; then
    echo "  Cursor hooks installed:" $(echo "$EVENTS_NOW" | cut -d' ' -f1 | sort -u)
else
    SYNCED=0; manual_steps "$CURSOR_HOOKS_FILE" "$EVENTS_NOW"
fi
echo "[4/5] Configuring Claude Code hooks..."
EVENTS_NOW="$(events_for claude)"
if sync_hooks claude "$CLAUDE_SETTINGS" "$EVENTS_NOW"; then
    echo "  Claude Code hooks installed:" $(echo "$EVENTS_NOW" | cut -d' ' -f1 | sort -u)
else
    SYNCED=0; manual_steps "$CLAUDE_SETTINGS" "$EVENTS_NOW"
fi
# Scripts and state of older versions, once no editor calls them anymore
if [ "$SYNCED" = "1" ]; then
    find "$HOOK_DIR" -mindepth 1 -maxdepth 1 ! -name "$(basename "$PLAY")" -exec rm -f {} +
    rm -f "$LEGACY_SEND" "$CONFIG_DIR"/wc3.pid "$CONFIG_DIR"/gnome.pid "$CONFIG_DIR"/gnome.stamp "$CONFIG_DIR"/gnome.token
fi

# --- 5. VS Code: Copilot agent hooks + extension (startup/shutdown) -------------------------------------
echo "[5/5] Configuring VS Code..."
# VS Code reads Copilot-format hook files from ~/.copilot/hooks/*.json by default (Claude-format files only
# behind chat.useClaudeHooks, which we don't touch). We own this file, so no merge is needed.
EVENTS_NOW="$(events_for vscode)"
if [ -n "$EVENTS_NOW" ]; then
    mkdir -p "$(dirname "$COPILOT_HOOKS_FILE")"
    {
        printf '{\n  "hooks": {'
        sep=""
        for event in $EVENTS_NOW; do
            printf '%s\n    "%s": [{ "type": "command", "command": "%s" }]' "$sep" "$event" "$PLAY"
            sep=","
        done
        printf '\n  }\n}\n'
    } > "$COPILOT_HOOKS_FILE"
    echo "  Copilot agent hooks written to ~/.copilot/hooks/wc3-sounds.json:" $EVENTS_NOW
else
    rm -f "$COPILOT_HOOKS_FILE"
fi
if ! command -v code >/dev/null 2>&1; then
    echo "  VS Code ('code' CLI) not found; skipping. Install the .vsix manually if you use VS Code."
elif ! has_word "$PACKS" "$THEME_PACK"; then
    code --uninstall-extension johnholz.wc3-sounds >/dev/null 2>&1 || true   # it only has the wc3 voices
elif fetch "$REPO_URL/extension/wc3-sounds-$EXT_VERSION.vsix" "$STAGE/wc3-sounds.vsix"; then
    code --install-extension "$STAGE/wc3-sounds.vsix" --force >/dev/null 2>&1 \
        && echo "  VS Code extension installed." \
        || echo "  Could not auto-install the VS Code extension; install the .vsix manually."
    # set theme in VS Code user settings (best-effort; a file we can't parse, e.g. with comments, is left alone)
    VSCODE_SETTINGS="$HOME/.config/Code/User/settings.json"
    [ "$PLATFORM" = "macos" ] && VSCODE_SETTINGS="$HOME/Library/Application Support/Code/User/settings.json"
    if command -v python3 >/dev/null 2>&1 && [ -d "$(dirname "$VSCODE_SETTINGS")" ]; then
        python3 - "$VSCODE_SETTINGS" "$THEME" <<'PYEOF' 2>/dev/null || echo "  Set \"wc3Sounds.theme\": \"$THEME\" in your VS Code settings (could not edit them safely)."
import json, os, sys
path, theme = sys.argv[1], sys.argv[2]
data = json.load(open(path)) if os.path.exists(path) else {}
if data.get("wc3Sounds.theme") != theme:
    data["wc3Sounds.theme"] = theme
    text = json.dumps(data, indent=2)
    with open(path, "w") as f:
        f.write(text)
PYEOF
    fi
else
    echo "  VS Code extension .vsix not available yet (will be on the GitHub release)."
fi

# Save state
echo "$VERSION" > "$CONFIG_DIR/version"
echo "$THEME"   > "$CONFIG_DIR/theme"
echo "$PACKS"   > "$CONFIG_DIR/packs"

# Platform desktop integration for Cursor wrapper
if [ "$PLATFORM" = "linux" ]; then
    cat > "$APPS_DIR/cursor.desktop" << EOF
[Desktop Entry]
Name=Cursor
Comment=The AI Code Editor.
GenericName=Text Editor
Exec=$BIN_DIR/cursor-with-sound %F
Icon=co.anysphere.cursor
Type=Application
StartupNotify=false
StartupWMClass=Cursor
Categories=TextEditor;Development;IDE;
MimeType=application/x-cursor-workspace;
Keywords=cursor;
EOF
    update-desktop-database "$APPS_DIR" 2>/dev/null || true
else
    WRAPPER_APP="$HOME/Applications/Cursor with Sound.app"
    mkdir -p "$WRAPPER_APP/Contents/MacOS" "$WRAPPER_APP/Contents/Resources"
    for app_path in "/Applications/Cursor.app" "$HOME/Applications/Cursor.app"; do
        if [ -f "$app_path/Contents/Resources/Cursor.icns" ]; then
            cp "$app_path/Contents/Resources/Cursor.icns" "$WRAPPER_APP/Contents/Resources/AppIcon.icns"
            break
        fi
    done
    cat > "$WRAPPER_APP/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>launcher</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>com.wc3-sounds.wrapper</string>
    <key>CFBundleName</key><string>Cursor with Sound</string>
    <key>CFBundleDisplayName</key><string>Cursor with Sound</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>10.13</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
    cat > "$WRAPPER_APP/Contents/MacOS/launcher" << EOF
#!/bin/bash
"$PLAY" startup &
CURSOR_BIN=""
for path in "/Applications/Cursor.app/Contents/MacOS/Cursor" "\$HOME/Applications/Cursor.app/Contents/MacOS/Cursor"; do
    [ -x "\$path" ] && { CURSOR_BIN="\$path"; break; }
done
[ -z "\$CURSOR_BIN" ] && { osascript -e 'display dialog "Cursor not found." buttons {"OK"} default button "OK" with icon stop'; exit 1; }
"\$CURSOR_BIN" "\$@"
"$PLAY" shutdown
EOF
    chmod +x "$WRAPPER_APP/Contents/MacOS/launcher"
    touch "$WRAPPER_APP"
fi

echo ""
echo "Done! Packs installed: $PACKS. Restart your editors to activate the hooks."
echo "Commands:"
echo "  Choose packs: curl -fsSL $REPO_URL/install.sh | bash -s -- --<pack> --<pack>"
echo "  Switch theme: curl -fsSL $REPO_URL/install.sh | bash -s -- --theme orc"
echo "  Uninstall:    curl -fsSL $REPO_URL/install.sh | bash -s -- --uninstall"
