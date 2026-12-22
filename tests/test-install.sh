#!/bin/bash
# Hermetic test for install.sh: installs into a throwaway $HOME from the local checkout
# (WC3_REPO_URL=file://...), with fake audio players that log what they were asked to play,
# then feeds each editor's real hook JSON into the generated script.
#
#   bash tests/test-install.sh          merges JSON with python3
#   bash tests/test-install.sh --jq     same, with python3 hidden so the jq path runs
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export TMPDIR="$T/tmp"   # so a leaked mktemp file from the installer shows up here
mkdir -p "$TMPDIR"

export HOME="$T/home"
export WC3_REPO_URL="file://$REPO"
export WC3_TEST_LOG="$T/played.log"
unset WC3_THEME WC3_GNOME
mkdir -p "$HOME" "$T/bin"

# Fake players / editor CLI, first in PATH. A clip "lasts" $WC3_TEST_LEN seconds (default: none).
for p in paplay aplay afplay; do
    printf '#!/bin/bash\n[ -f "$1" ] || exit 1\necho "$1" >> "$WC3_TEST_LOG"\n[ -z "${WC3_TEST_LEN:-}" ] || { sleep "$WC3_TEST_LEN"; echo "end $1" >> "$WC3_TEST_LOG"; }\n' > "$T/bin/$p"
done
printf '#!/bin/bash\necho "$*" >> "%s"\n' "$T/code.log" > "$T/bin/code"
chmod +x "$T/bin"/*
export PATH="$T/bin:$PATH"

# --jq: hide python3 so the installer takes the jq merge path
JQ_MODE=0
if [ "${1:-}" = "--jq" ]; then
    JQ_MODE=1
    mkdir -p "$T/sysbin"
    for d in /usr/local/bin /usr/bin /bin; do
        for f in "$d"/*; do
            n="$(basename "$f")"
            case "$n" in python|python3*) continue ;; esac
            [ -e "$T/sysbin/$n" ] || ln -s "$f" "$T/sysbin/$n"
        done
    done
    export PATH="$T/bin:$T/sysbin"
    command -v python3 >/dev/null && { echo "python3 still visible; --jq mode broken"; exit 1; }
    echo "(jq merge path: python3 hidden)"
fi

PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  ok   - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }
check() { # check <desc> <cmd...>
    local d="$1"; shift
    if "$@" >/dev/null 2>&1; then ok "$d"; else fail "$d"; fi
}
same() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1" "got '$2', want '$3'"; fi; }   # same <desc> <got> <want>

CURSOR_HOOKS="$HOME/.cursor/hooks.json"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"
COPILOT_HOOKS="$HOME/.copilot/hooks/wc3-sounds.json"
CONFIG_DIR="$HOME/.config/wc3-sounds"
SOUNDS="$HOME/.local/share/wc3-sounds"
[ "$(uname -s)" = "Darwin" ] && SOUNDS="$HOME/Library/Application Support/wc3-sounds"
PLAY_SH="$CONFIG_DIR/claude-hooks/play.sh"

install() { bash "$REPO/install.sh" "$@" </dev/null >"$T/install.log" 2>&1; }
must_install() { install "$@" || fail "install.sh $* exits 0" "$(tail -3 "$T/install.log")"; }
jqh() { jq -r "$1" "$CURSOR_HOOKS"; }
jqc() { jq -r "$1" "$CLAUDE_SETTINGS"; }
packs() { (cd "$SOUNDS" && ls | sort | tr '\n' ' '); }
# Our events in each file, as "Event[matcher]" words
ours_claude() { jqc '[.hooks // {} | to_entries[] | .key as $k | .value[] | select(any(.hooks[]; .command | test("wc3-sounds"))) | $k + (if .matcher then "[" + .matcher + "]" else "" end)] | sort | join(" ")'; }
ours_cursor() { jqh '[.hooks // {} | to_entries[] | .key as $k | .value[] | select(.command | test("wc3-sounds|play-send-sound")) | $k] | sort | join(" ")'; }
ours_vscode() { jq -r '.hooks | keys | join(" ")' "$COPILOT_HOOKS"; }

# Pre-existing user config that the installer must preserve
mkdir -p "$HOME/.cursor" "$HOME/.claude"
cat > "$CURSOR_HOOKS" <<'EOF'
{ "version": 1, "hooks": { "beforeShellExecution": [ { "command": "/usr/local/bin/audit.sh" } ] } }
EOF
cat > "$CLAUDE_SETTINGS" <<'EOF'
{ "model": "opus", "hooks": { "Notification": [ { "hooks": [ { "type": "command", "command": "/usr/local/bin/notify.sh" } ] } ] } }
EOF

echo "== packs follow RULES.md"
LINT="$(bash "$REPO/tests/lint-packs.sh" 2>&1)" && ok "tests/lint-packs.sh finds no problem" || fail "tests/lint-packs.sh finds no problem" "$LINT"

echo "== first install without a choice: no default, it asks"
install; same "nobody to ask: fails" "$?" "1"
for q in 'Which voices' '--wc3 *Warcraft III' '--lol *League of Legends' 'With the Barony gnome' '--theme orc (Peon)'; do
    check "prints the question: $q"   grep -q -- "$q" "$T/install.log"
done
check "and installs nothing"          test ! -e "$CONFIG_DIR" -a ! -e "$SOUNDS"
if script --version 2>/dev/null | grep -q util-linux; then
    ask() { printf "$1" | script -qec "cat '$REPO/install.sh' | bash" /dev/null >"$T/install.log" 2>&1; }   # like curl | bash in a terminal
    ask '1 2\nn\n2\n'
    same "in a terminal: both voices, no gnome, the Peon" "$(packs)$(ls "$SOUNDS/wc3")" "lol wc3 orc"
    install --uninstall; ask '2\ny\n'
    same "League with the gnome (no Peon or Peasant question)" "$(packs)" "gnome lol "
    install --uninstall; ask '0\nn\n'
    check "none at all: installs nothing" test ! -e "$SOUNDS"
fi

echo "== --theme alone: wc3 + gnome, twice (must be idempotent)"
must_install --theme human
# the user adds a hook of their own inside the very entry we created (same "hooks" array as our command)
jq '(.hooks.UserPromptSubmit[0].hooks) += [{"type":"command","command":"/usr/local/bin/friday.sh","timeout":10}]' "$CLAUDE_SETTINGS" > "$T/s.json" && mv "$T/s.json" "$CLAUDE_SETTINGS"
must_install --theme human
same "packs: wc3 + gnome"             "$(packs)" "gnome wc3 "
same "Claude Code events"             "$(ours_claude)" "MessageDisplay PermissionRequest PostToolUse[Write|Edit|MultiEdit] PreCompact SessionStart Stop StopFailure UserPromptSubmit"
same "Cursor events"                  "$(ours_cursor)" "afterAgentResponse afterFileEdit beforeSubmitPrompt preCompact stop"
same "VS Code events (no SessionStart: the extension plays startup)" "$(ours_vscode)" "PostToolUse PreCompact Stop UserPromptSubmit"
same "VS Code entries are type: command" "$(jq -r '[.hooks[][] | .type] | unique | join(",")' "$COPILOT_HOOKS")" "command"
same "one script everywhere (Cursor imports Claude hooks and dedupes by command)" \
    "$( { jqh '.hooks[][] | .command'; jqc '.hooks[][] | .hooks[].command'; jq -r '.hooks[][] | .command' "$COPILOT_HOOKS"; } | grep wc3-sounds | sort -u)" "$PLAY_SH"
check "the script is executable"      test -x "$PLAY_SH"
same "keeps the user's settings"      "$(jqc '.model')" "opus"
same "keeps the user's Claude hook"   "$(jqc '.hooks.Notification[0].hooks[0].command')" "/usr/local/bin/notify.sh"
same "keeps the user's Cursor hook"   "$(jqh '.hooks.beforeShellExecution[0].command')" "/usr/local/bin/audit.sh"
same "keeps version: 1"               "$(jqh '.version')" "1"
same "keeps a user hook that shares our entry" "$(jqc '[.hooks.UserPromptSubmit[].hooks[] | select(.command == "/usr/local/bin/friday.sh") | .timeout] | tostring')" "[10]"
same "only the chosen theme is installed" "$(ls "$SOUNDS/wc3" | tr '\n' ' ')" "human "
check "VS Code extension installed"   grep -q -- '--install-extension' "$T/code.log"
check "no temp file left"             test -z "$(ls -A "$TMPDIR")"

# --- play.sh behaviour -------------------------------------------------------
# run <json>: forget cooldowns and players, call the hook, wait for the (async) player.
# Sets $OUT (stdout) and $PLAYED (clips played, relative to the sounds folder).
reset() { rm -f "$CONFIG_DIR"/*.stamp "$CONFIG_DIR"/*.pid "$CONFIG_DIR"/*.token "$CONFIG_DIR/turn.end" "$WC3_TEST_LOG"; }
played() { sed "s#$SOUNDS/##" "$WC3_TEST_LOG" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
run() {
    reset
    OUT="$(printf '%s' "$1" | bash "$PLAY_SH")"
    local i=0
    while [ $i -lt "${2:-30}" ] && [ ! -s "$WC3_TEST_LOG" ]; do sleep 0.1; i=$((i + 1)); done
    PLAYED="$(played)"
}
plays()  { run "$3"; if [[ "$PLAYED" =~ ^($2)$ ]]; then ok "$1"; else fail "$1" "played: '$PLAYED', want $2"; fi; }   # plays <desc> <clip regex> <json>
silent() { run "$2" 8; same "$1" "$PLAYED" ""; }
stdout() { same "  ... and answers '$1' on stdout" "$OUT" "$1"; }
GNOME='gnome/gnome[1-8]\.wav'

echo "== wc3: startup, send, your turn"
plays  "Claude SessionStart"               wc3/human/startup.wav  '{"session_id":"s","hook_event_name":"SessionStart","source":"startup"}'
silent "Cursor sessionStart is silent (the wrapper plays startup)" '{"hook_event_name":"sessionStart","session_id":"s"}'
plays  "Claude / VS Code UserPromptSubmit" wc3/human/send.wav     '{"session_id":"s","hook_event_name":"UserPromptSubmit","prompt":"hi"}'
plays  "Cursor beforeSubmitPrompt"         wc3/human/send.wav     '{"hook_event_name":"beforeSubmitPrompt","prompt":"hi"}'
stdout '{"continue": true}'
plays  "Claude / VS Code Stop"             wc3/human/shutdown.wav '{"session_id":"s","hook_event_name":"Stop","stop_hook_active":false}'
plays  "Cursor stop"                       wc3/human/shutdown.wav '{"hook_event_name":"stop","status":"completed","loop_count":0}'
for tool in AskUserQuestion ExitPlanMode Bash; do
    plays "Claude PermissionRequest ($tool)" wc3/human/shutdown.wav "{\"session_id\":\"s\",\"hook_event_name\":\"PermissionRequest\",\"tool_name\":\"$tool\",\"tool_input\":{}}"
    stdout ''   # anything here could answer the dialog
done
plays  "an API error that ends the answer still says it is your turn (no pack has 'error')" wc3/human/shutdown.wav '{"hook_event_name":"StopFailure","error":"rate_limit"}'
silent "a failing tool is silent (no pack has 'error')" '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","error":"exit 1"}'
run '' 5; reset; bash "$PLAY_SH" shutdown
same   "the Cursor wrapper's call returns after the clip was played" "$(played)" "wc3/human/shutdown.wav"

echo "== gnome: Cursor"
plays  "afterAgentResponse"                  "$GNOME" '{"conversation_id":"c","generation_id":"g","hook_event_name":"afterAgentResponse","cursor_version":"3.9.16","workspace_roots":["/w"],"text":"done"}'
stdout '{}'
plays  "afterFileEdit on .cursor/rules"      "$GNOME" '{"hook_event_name":"afterFileEdit","file_path":"/w/.cursor/rules/style.mdc","edits":[{"old_string":"a","new_string":"b"}]}'
plays  "afterFileEdit on .cursor/plans"      "$GNOME" '{"hook_event_name":"afterFileEdit","file_path":"/w/.cursor/plans/feature.plan.md","edits":[]}'
plays  "afterFileEdit on AGENTS.md"          "$GNOME" '{"hook_event_name":"afterFileEdit","file_path":"/w/AGENTS.md","edits":[]}'
plays  "afterFileEdit on .cursorrules"       "$GNOME" '{"hook_event_name":"afterFileEdit","file_path":"/w/.cursorrules","edits":[]}'
silent "afterFileEdit on ordinary source is silent" '{"hook_event_name":"afterFileEdit","file_path":"/w/src/app.js","edits":[]}'
plays  "preCompact"                          "$GNOME" '{"hook_event_name":"preCompact","trigger":"auto","context_usage_percent":91}'

echo "== gnome: VS Code"
plays  "PostToolUse on any tool (no per-message event there)" "$GNOME" '{"timestamp":"2026-09-14T13:00:00Z","cwd":"/w","hook_event_name":"PostToolUse","tool_name":"editFiles","tool_input":{"filePath":"/w/src/app.js"},"tool_response":{}}'
stdout '{}'
plays  "PostToolUse on a non-file tool"      "$GNOME" '{"timestamp":"2026-09-14T13:00:00Z","hook_event_name":"PostToolUse","tool_name":"runInTerminal","tool_input":{"command":"ls"}}'
plays  "PreCompact"                          "$GNOME" '{"timestamp":"2026-09-14T13:00:00Z","hook_event_name":"PreCompact"}'

echo "== gnome: Claude Code"
LAST_MSG='{"session_id":"s","hook_event_name":"MessageDisplay","turn_id":"t","message_id":"m","index":3,"final":true,"delta":"bye"}'
silent "PostToolUse on ordinary source is silent" '{"session_id":"s","transcript_path":"/t","cwd":"/w","hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"/w/src/app.js"}}'
plays  "PostToolUse on a memory file"        "$GNOME" '{"session_id":"s","hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"/h/.claude/projects/-w/memory/x.md","content":"y"}}'
plays  "PostToolUse on a plan"               "$GNOME" '{"session_id":"s","hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"/h/.claude/plans/x.md","content":"y"}}'
plays  "PostToolUse on CLAUDE.md"            "$GNOME" '{"session_id":"s","hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"/w/CLAUDE.md"}}'
silent "a Claude tool whose name only contains Write is silent" '{"session_id":"s","hook_event_name":"PostToolUse","tool_name":"TodoWrite","tool_input":{"todos":[]}}'
plays  "MessageDisplay final:true"           "$GNOME" "$LAST_MSG"
stdout ''   # it would replace the text on screen
silent "MessageDisplay final:false is silent" '{"session_id":"s","hook_event_name":"MessageDisplay","turn_id":"t","message_id":"m","index":0,"final":false,"delta":"hi"}'
plays  "PreCompact"                          "$GNOME" '{"session_id":"s","hook_event_name":"PreCompact","trigger":"auto"}'
silent "MCP tool (name contains Edit) on an ordinary file is silent" '{"session_id":"s","transcript_path":"/t","hook_event_name":"PostToolUse","tool_name":"mcp__notion__EditPage","tool_input":{"file_path":"/w/src/app.js"}}'
plays  "MCP tool on a memory file"           "$GNOME" '{"session_id":"s","transcript_path":"/t","hook_event_name":"PostToolUse","tool_name":"mcp__fs__WriteFile","tool_input":{"file_path":"/h/.claude/projects/-w/memory/x.md"}}'

echo "== unknown input is silent, indented JSON works"
silent "unknown event"                       '{"session_id":"s","hook_event_name":"TeammateIdle"}'
silent "empty stdin"                         ''
silent "garbage stdin"                       '{"foo":"bar"}'
plays  "pretty-printed Cursor afterFileEdit" "$GNOME" "$(printf '{\n  "hook_event_name": "afterFileEdit",\n  "file_path": "/w/.cursor/rules/a.mdc",\n  "edits": []\n}')"
plays  "pretty-printed VS Code PostToolUse"  "$GNOME" "$(printf '{\n  "timestamp": "2026-09-14T13:00:00Z",\n  "hook_event_name": "PostToolUse",\n  "tool_name": "editFiles",\n  "tool_input": {\n    "filePath": "/w/src/app.js"\n  }\n}')"
silent "pretty-printed Claude PostToolUse on an ordinary file" "$(printf '{\n  "session_id": "s",\n  "hook_event_name": "PostToolUse",\n  "tool_name": "Edit",\n  "tool_input": {\n    "file_path": "/w/src/app.js"\n  }\n}')"

echo "== one sound at a time"
hook() { printf '%s' "$1" | bash "$PLAY_SH" >/dev/null; }
STOP='{"hook_event_name":"Stop"}'; SEND='{"hook_event_name":"UserPromptSubmit","prompt":"hi"}'
reset; hook "$LAST_MSG"; hook "$LAST_MSG"; sleep 1
same  "two messages within 3 s -> one gnome" "$(played | wc -w | tr -d ' ')" "1"
reset; hook "$STOP"; hook "$LAST_MSG"; sleep 1.2
same  "Stop, then the last message's gnome -> only the voice" "$(played)" "wc3/human/shutdown.wav"
reset; hook "$LAST_MSG"; hook "$STOP"; sleep 1.2
same  "last message's gnome, then Stop -> only the voice"     "$(played)" "wc3/human/shutdown.wav"
reset; echo "$(( $(date +%s) - 5 ))" > "$CONFIG_DIR/turn.end"; hook "$LAST_MSG"; sleep 1
if [[ "$(played)" =~ ^$GNOME$ ]]; then ok "the gnome is back once the turn goes on (question answered 5 s ago)"; else fail "the gnome is back once the turn goes on" "$(played)"; fi
export WC3_TEST_LEN=1
reset; hook "$SEND"; sleep 0.2; hook "$LAST_MSG"; sleep 2.6
if [[ "$(played)" =~ ^wc3/human/send.wav\ end\ wc3/human/send.wav\ $GNOME\ end\ $GNOME$ ]]; then ok "the gnome waits for a voice to finish"; else fail "the gnome waits for a voice to finish" "$(played)"; fi
reset; hook "$LAST_MSG"; sleep 0.6; hook "$SEND"; sleep 1.4
if [[ "$(played)" =~ ^$GNOME\ wc3/human/send.wav\ end\ wc3/human/send.wav$ ]]; then ok "a voice cuts a gnome that is playing"; else fail "a voice cuts a gnome that is playing" "$(played)"; fi
reset; hook "$SEND"; sleep 0.3; hook "$STOP"; sleep 1.4
same  "a new voice cuts the previous one" "$(played)" "wc3/human/send.wav wc3/human/shutdown.wav end wc3/human/shutdown.wav"
reset; sleep 30 & BYSTANDER=$!; echo "$BYSTANDER x" > "$CONFIG_DIR/voice.pid"; hook "$SEND"; sleep 0.3
check "a stale pid that now belongs to another program is left alone" kill -0 "$BYSTANDER"
kill "$BYSTANDER"; wait "$BYSTANDER" 2>/dev/null
unset WC3_TEST_LEN; sleep 1   # let that last clip end

echo "== --wc3 --lol --gnome --theme orc"
must_install --wc3 --lol --gnome --theme orc
same  "packs"         "$(packs)" "gnome lol wc3 "
same  "Claude events" "$(ours_claude)" "MessageDisplay PermissionRequest PostToolUseFailure PostToolUse[Bash|mcp__.*pull_request.*] PostToolUse[Write|Edit|MultiEdit] PreCompact PreToolUse[Agent|Task|SendMessage] SessionStart Stop StopFailure UserPromptSubmit"
same  "Cursor events" "$(ours_cursor)" "afterAgentResponse afterFileEdit afterShellExecution beforeSubmitPrompt preCompact stop subagentStart"
same  "send: one clip of each pack to pick from, never both at once" "$(sed "s#$SOUNDS/##" "$CONFIG_DIR/moments/send" | sort | tr '\n' ' ')" "lol/rammus_ok.wav wc3/orc/send.wav "
plays "send plays one of them" 'lol/rammus_ok.wav|wc3/orc/send.wav' "$SEND"
plays "done is still the Peon" wc3/orc/shutdown.wav "$STOP"

echo "== lol"
PR_RESP='"tool_response":{"stdout":"https://github.com/acme/app/pull/42\n"}'
plays  "Claude: Agent tool -> Rammus"          lol/rammus_ok.wav '{"hook_event_name":"PreToolUse","tool_name":"Agent","tool_input":{"prompt":"x"}}'
stdout '{}'
plays  "Claude: SendMessage -> Rammus"         lol/rammus_ok.wav '{"hook_event_name":"PreToolUse","tool_name":"SendMessage","tool_input":{}}'
silent "Claude: other PreToolUse is silent"                      '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{}}'
plays  "Cursor: subagentStart -> Rammus"       lol/rammus_ok.wav '{"hook_event_name":"subagentStart"}'
plays  "Claude: gh pr create printed the PR URL -> Yasuo" lol/yasuo_sorye_ge_ton.wav "{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"gh pr create --fill\"},$PR_RESP}"
silent "Claude: gh pr view (no create) is silent"                "{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"gh pr view 42\"},$PR_RESP}"
silent "Claude: gh pr create without a URL is silent"            '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":{"stdout":"aborted"}}'
silent "Claude: a PR URL in the command, not in the output, is silent" '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"gh pr create -b \"after https://github.com/acme/app/pull/3\""},"tool_response":{"stdout":"aborted"}}'
plays  "Claude: MCP create_pull_request -> Yasuo" lol/yasuo_sorye_ge_ton.wav '{"hook_event_name":"PostToolUse","tool_name":"mcp__github__create_pull_request","tool_input":{}}'
plays  "Cursor: afterShellExecution gh pr create -> Yasuo" lol/yasuo_sorye_ge_ton.wav '{"hook_event_name":"afterShellExecution","command":"gh pr create -t x -b y","output":"https://github.com/acme/app/pull/7"}'
silent "Cursor: gh pr create that failed is silent"              '{"hook_event_name":"afterShellExecution","command":"gh pr create -b https://github.com/acme/app/pull/3","output":"error"}'
plays  "Claude: a failing tool -> Singed"      lol/singed_death.wav '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","error":"exit 1"}'
plays  "Claude: StopFailure -> Singed"         lol/singed_death.wav '{"hook_event_name":"StopFailure","error":"rate_limit"}'
plays  "Cursor: stop with status error -> Singed" lol/singed_death.wav '{"hook_event_name":"stop","status":"error"}'
plays  "Cursor: stop completed -> the Peon"    wc3/orc/shutdown.wav '{"hook_event_name":"stop","status":"completed"}'
reset
for i in 1 2 3 4 5 6 7 8; do hook '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash"}' & done; wait; sleep 0.5
same   "eight tools failing at once -> one death" "$(played)" "lol/singed_death.wav"
reset; hook '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash"}'; hook '{"hook_event_name":"StopFailure","error":"rate_limit"}'; hook "$LAST_MSG"; sleep 1.2
same   "a tool fails and then an API error ends the answer: both sound, and the gnome does not follow" "$(played)" "lol/singed_death.wav lol/singed_death.wav"

echo "== which packs get installed"
must_install
same  "no flags: keeps the packs you have" "$(packs)" "gnome lol wc3 "
same  "no flags: keeps the theme"          "$(ls "$SOUNDS/wc3")" "orc"
must_install --lol; : > "$T/code.log"; must_install --lol
same  "--lol alone: exactly that pack"     "$(packs)" "lol "
same  "its hooks, and no others"           "$(ours_claude)" "PostToolUseFailure PostToolUse[Bash|mcp__.*pull_request.*] PreToolUse[Agent|Task|SendMessage] StopFailure UserPromptSubmit"
check "without wc3, its VS Code extension goes too" grep -q -- '--uninstall-extension' "$T/code.log"
silent "a moment no installed pack has is silent" "$STOP"
must_install --lol --theme human
same  "--theme brings wc3 along"           "$(packs)" "lol wc3 "
must_install --wc3 --gnome --lol --no-gnome
same  "--no-gnome wins"                    "$(packs)" "lol wc3 "
same  "and leaves no gnome event"          "$(ours_cursor)" "afterShellExecution beforeSubmitPrompt stop subagentStart"
WC3_GNOME=0 must_install --wc3 --gnome
same  "WC3_GNOME=0 too"                    "$(packs)" "wc3 "
BEFORE="$(cat "$CLAUDE_SETTINGS" "$CURSOR_HOOKS" "$CONFIG_DIR/packs"; packs)"
install --wc3 --nosuchpack; same "an unknown pack fails" "$?" "1"
check "and says which one"                 grep -q -- '--nosuchpack' "$T/install.log"
same  "and changes nothing"                "$(cat "$CLAUDE_SETTINGS" "$CURSOR_HOOKS" "$CONFIG_DIR/packs"; packs)" "$BEFORE"
install --No-Such; same "a malformed option fails" "$?" "1"

echo "== a new pack is only a folder (RULES.md)"
mkdir "$T/repo"; cp -R "$REPO/install.sh" "$REPO/sounds" "$REPO/tests" "$REPO/README.md" "$T/repo/"; echo '| `--fakepack` | x | x |' >> "$T/repo/README.md"; echo fakepack >> "$T/repo/sounds/packs.txt"; mkdir -p "$T/repo/sounds/fakepack/deep"
cp "$REPO/sounds/gnome/gnome4.wav" "$T/repo/sounds/fakepack/secret.wav"; cp "$REPO/sounds/gnome/gnome5.wav" "$T/repo/sounds/fakepack/deep/hey.wav"
printf 'title Fake pack\r\n\r\n# CRLF and no newline at the end\r\ndone,compact secret.wav\r\nerror deep/hey.wav secret.wav' > "$T/repo/sounds/fakepack/pack.txt"
check "lint accepts it"                    bash "$T/repo/tests/lint-packs.sh" "$T/repo"
WC3_REPO_URL="file://$T/repo" must_install --fakepack
same  "--fakepack installs it"             "$(packs)" "fakepack "
plays "and its sounds play"                fakepack/secret.wav "$STOP"
plays "two clips for a moment: one of them" 'fakepack/(secret|deep/hey)\.wav' '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash"}'

echo "== lint-packs.sh catches what RULES.md forbids"
lint_says() { # lint_says <desc> <expected text>, then undo the damage
    local out; out="$(bash "$T/repo/tests/lint-packs.sh" "$T/repo" 2>&1)"
    if [ $? -eq 1 ] && [[ "$out" == *"$2"* ]]; then ok "$1"; else fail "$1" "$out"; fi
    rm -rf "$T/repo/sounds" "$T/repo/install.sh"; cp -R "$REPO/install.sh" "$REPO/sounds" "$REPO/README.md" "$T/repo/"
}
L="$T/repo/sounds/lol"
echo "victory rammus_ok.wav" >> "$L/pack.txt";            lint_says "unknown moment"           "unknown moment 'victory'"
echo "done ghost.wav" >> "$L/pack.txt";                   lint_says "missing clip"             "lol/ghost.wav: named in pack.txt but missing"
cp "$L/rammus_ok.wav" "$L/extra.wav";                     lint_says "clip nobody uses"         "lol/extra.wav: not used"
printf 'ID3 not a wav, just some bytes to fill a header...' > "$L/rammus_ok.wav"; lint_says "wrong audio format" "lol/rammus_ok.wav: must be WAV PCM"
head -c 200000 /dev/zero >> "$L/rammus_ok.wav";           lint_says "clip too long"            "lol/rammus_ok.wav: longer than 3 s"
echo "done ../gnome/gnome1.wav" >> "$L/pack.txt";         lint_says "path outside the pack"    "bad file name"
sed -i.bak '/^| `--lol` |/d' "$T/repo/README.md";         lint_says "pack missing from the README table" "README.md: --lol is not in the table"
echo fakepack >> "$T/repo/sounds/packs.txt";                 lint_says "packs.txt names a pack that is not there" "there is no sounds/fakepack"
sed -i.bak '/^lol$/d' "$T/repo/sounds/packs.txt"; rm "$T/repo/sounds/packs.txt.bak"; lint_says "packs.txt misses a pack" "sounds/packs.txt: lol is missing"
rm "$L/pack.txt";                                         lint_says "no pack.txt"              "sounds/lol: no pack.txt"
mv "$L" "$T/repo/sounds/League-2";                        lint_says "folder name is not a flag" "sounds/League-2: the folder name is the flag"
echo '[ "$LOL" = 1 ] && echo lol' >> "$T/repo/install.sh"; lint_says "code for one pack in install.sh" "install.sh: mentions the pack 'lol'"

echo "== update from v2.3 (five scripts) replaces every old hook"
OLD="$CONFIG_DIR/claude-hooks"; LEGACY="$HOME/.cursor/hooks/play-send-sound.sh"
mkdir -p "$(dirname "$LEGACY")"; touch "$LEGACY" "$OLD/startup.sh" "$OLD/send.sh" "$OLD/shutdown.sh" "$OLD/gnome.sh" "$OLD/lol.sh"; rm -f "$PLAY_SH" "$CONFIG_DIR/packs"
jq --arg d "$OLD" '.hooks = {"UserPromptSubmit":[{"hooks":[{"type":"command","command":($d+"/send.sh")},{"type":"command","command":"/usr/local/bin/friday.sh"}]}],"Stop":[{"hooks":[{"type":"command","command":($d+"/shutdown.sh")}]}],"PostToolUse":[{"matcher":"Write|Edit|MultiEdit","hooks":[{"type":"command","command":($d+"/gnome.sh")}]},{"matcher":"Bash","hooks":[{"type":"command","command":($d+"/lol.sh")}]}]}' "$CLAUDE_SETTINGS" > "$T/s.json" && mv "$T/s.json" "$CLAUDE_SETTINGS"
printf '{"version":1,"hooks":{"beforeSubmitPrompt":[{"command":"%s"}],"stop":[{"command":"%s"}],"beforeShellExecution":[{"command":"/usr/local/bin/audit.sh"}]}}' "$LEGACY" "$OLD/shutdown.sh" > "$CURSOR_HOOKS"
must_install --theme orc
same  "packs: wc3 + gnome, as before"      "$(packs)" "gnome wc3 "
same  "only the new script is called"      "$( { jqh '.hooks[][] | .command'; jqc '.hooks[][] | .hooks[].command'; } | grep -E 'wc3-sounds|play-send' | sort -u)" "$PLAY_SH"
same  "old scripts are gone"               "$(ls "$OLD") $(ls "$(dirname "$LEGACY")")" "play.sh "
same  "the user's hooks are still there"   "$(jqc '[.hooks[][] | .hooks[].command] | map(select(test("local/bin"))) | join(" ")') $(jqh '.hooks.beforeShellExecution[0].command')" "/usr/local/bin/friday.sh /usr/local/bin/audit.sh"

rm -f "$CONFIG_DIR/packs"; must_install   # v2.3 installed with --no-gnome: no packs file, no gnome.sh
same  "v2.3 without the gnome stays without it" "$(packs)" "wc3 "
must_install --wc3 --gnome

echo "== uninstall"
install --uninstall; same "exits 0" "$?" "0"
same  "Claude: our hooks gone, the user's kept" "$(jqc '[.hooks[][] | .hooks[].command] | join(" ")')" "/usr/local/bin/friday.sh"
same  "Claude: settings kept"              "$(jqc '.model')" "opus"
same  "Cursor: our hooks gone, the user's kept" "$(jqh '[.hooks[][] | .command] | join(" ")')" "/usr/local/bin/audit.sh"
check "files gone"                         test ! -e "$CONFIG_DIR" -a ! -e "$SOUNDS" -a ! -e "$COPILOT_HOOKS" -a ! -e "$HOME/.local/bin/cursor-with-sound"
check "empty ~/.copilot/hooks dir removed" test ! -d "$HOME/.copilot/hooks"
rm -f "$CURSOR_HOOKS"; must_install --wc3
same  "Cursor hooks.json created when missing" "$(jqh '.version')" "1"
install --uninstall
check "and removed again (nothing of the user's was in it)" test ! -e "$CURSOR_HOOKS"

echo "== a file that is not valid JSON is left alone"
printf '{ this is not json' > "$CURSOR_HOOKS"
VSCODE="$HOME/.config/Code/User/settings.json"; [ "$(uname -s)" = "Darwin" ] && VSCODE="$HOME/Library/Application Support/Code/User/settings.json"
mkdir -p "$(dirname "$VSCODE")"; printf '{\n  // my comment\n  "editor.fontSize": 14\n}\n' > "$VSCODE"; cp "$VSCODE" "$T/vscode.before"
install --theme human; same "installer exits 0" "$?" "0"
same  "hooks.json untouched"               "$(cat "$CURSOR_HOOKS")" "{ this is not json"
check "VS Code settings with comments untouched" cmp "$VSCODE" "$T/vscode.before"
check "says what to add by hand"           grep -q "beforeSubmitPrompt -> $PLAY_SH" "$T/install.log"
check "does not claim success"             bash -c "! grep -q 'Cursor hooks installed' '$T/install.log'"
install --uninstall
check "uninstall says so too"              grep -q "edit $CURSOR_HOOKS" "$T/install.log"
check "and keeps the script that file may still call" test -x "$PLAY_SH"
rm -f "$CURSOR_HOOKS"
if [ "$JQ_MODE" = 0 ]; then
    echo '{ "editor.fontSize": 14 }' > "$VSCODE"; must_install --theme orc
    same "VS Code settings without comments get the theme, and keep the rest" "$(jq -c . "$VSCODE")" '{"editor.fontSize":14,"wc3Sounds.theme":"orc"}'
fi
check "no temp file left"                  test -z "$(ls -A "$TMPDIR")"

echo ""
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
