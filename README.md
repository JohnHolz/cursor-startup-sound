# WC3 Editor Sounds 🔊

Game voices in your editor: when it **opens** and **closes**, when you **send a message to the AI**, when the AI
**finishes or stops to wait for you**, and more. Pick your sound packs, one flag each:

```bash
install.sh --wc3 --lol --gnome
```

| Pack | Voices | When |
|------|--------|------|
| `--wc3` | Warcraft III: Peon (`--theme orc`) or Peasant (`--theme human`) | open, close, send, AI finished or waiting for you |
| `--gnome` | Barony gnome, one of 8 random squeaks | each AI message mid-work, memory / plan / instruction edits, context compaction |
| `--lol` | League of Legends: Rammus *"OK"*, Yasuo *"Sorye ge ton"*, Singed's death | send and handing work to another agent, pull request opened, something failed |

If two packs have a sound for the same moment, one of them is picked at random. **Want to add a pack?** It is a folder
with the clips and a small text file, no code: see [RULES.md](RULES.md).

The `--wc3` voices:

| Theme | Voice | Open | Send | Close / AI finished |
|-------|-------|------|------|---------------------|
| `human` | Peasant | *"Ready to work!"* | *"Yes?"* | *"Job's done"* |
| `orc`   | Peon    | *"Ready to work!"* | *"What you want?"* | *"Work complete!"* |

Works in **Cursor**, **VS Code**, and **Claude Code** — installable via **CLI** or as a **VS Code extension**.

---

## Install with Claude

Paste this into [Claude Code](https://claude.com/claude-code):

```
Install https://github.com/JohnHolz/cursor-startup-sound
```

Claude asks which voices you want, with or without the gnome, and Peon or Peasant. Then it installs them.

### For Claude, or any other AI agent

Someone who gives you this link wants the sounds on their machine. Which ones is their choice, so **ask before
installing**: in their language, all the questions at once, with your question tool if you have one. Skip whatever they
have already told you.

1. **Which voices?** One or more. Offer every pack in the table at the top except the gnome: Warcraft III (`--wc3`),
   League of Legends (`--lol`).
2. **With the gnome or without?** With: add `--gnome`. Without: leave it out.
3. **Peon or Peasant?** Only counts with `--wc3`: `--theme orc` is the Peon, `--theme human` the Peasant.

Then run the installer with their flags. On Linux and macOS:

```bash
f=$(mktemp) && curl -fsSL https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.sh -o "$f" && bash "$f" --wc3 --theme orc --gnome
```

- Exactly the packs named are installed. If `~/.config/wc3-sounds/packs` exists, they already have the ones it lists: name
  those too if they want to keep them.
- On Windows only Warcraft III and the gnome are available. Ask questions 2 and 3, and use the PowerShell command below
  with `--theme`, plus `--no-gnome` if they don't want it.
- Tell them what changed: hooks in `~/.claude/settings.json`, `~/.cursor/hooks.json` and `~/.copilot/hooks/`, a Cursor
  launcher, and the VS Code extension. Their own hooks and settings are kept, and `--uninstall` undoes it.
- Check with them that it works: `~/.config/wc3-sounds/claude-hooks/play.sh send` plays a sound (with only the gnome
  installed, use `message` instead of `send`). Then they restart their editors.
- If you can't run commands on their machine, ask the same questions and give them the command.

---

## What works where

| Moment | Claude Code | Cursor | VS Code* |
|--------|-------------|--------|----------|
| open | `SessionStart` | wrapper script | extension |
| close | — | wrapper script | extension |
| send | `UserPromptSubmit` | `beforeSubmitPrompt` | `UserPromptSubmit` |
| AI finished | `Stop` | `stop` | `Stop` |
| AI waiting for you (question, plan, permission) | `PermissionRequest` | — | — |
| work handed to another agent | `PreToolUse` (`Agent`, `Task`, `SendMessage`) | `subagentStart` | — |
| pull request opened | `PostToolUse` (`gh pr create` printed the PR's URL, or an MCP `create_pull_request` tool) | `afterShellExecution` (same check) | — |
| something failed | `PostToolUseFailure`, `StopFailure` | `stop` with `status: "error"` | — |
| AI message mid-work | `MessageDisplay` | `afterAgentResponse` | `PostToolUse` (every tool call) |
| memory / plan / instructions edited | `PostToolUse` | `afterFileEdit` | — |
| context compacted | `PreCompact` | `preCompact` | `PreCompact` |

The hooks live in `~/.claude/settings.json`, `~/.cursor/hooks.json` and `~/.copilot/hooks/wc3-sounds.json`. Only the
events your packs use are registered.

\* VS Code: everything but open and close rides on **Copilot agent hooks** (Preview, `chat.useHooks`, on by default), so
it plays in Copilot's agent mode, not in other chat extensions. The extension has the `--wc3` voices only; its optional
send keybinding (off by default) stays as a fallback for other chats. If you have turned on `chat.useClaudeHooks`,
VS Code also runs the Claude Code hooks from `~/.claude/settings.json` and every voice would play twice; in that case
delete `~/.copilot/hooks/wc3-sounds.json` and let the Claude Code hooks do the work.

---

## Install — CLI (Cursor + VS Code + Claude Code)

Configures all three at once.

### Linux / macOS
```bash
# choose your packs:
curl -fsSL https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.sh | bash -s -- --wc3 --theme orc --lol --gnome
# the default, --wc3 --gnome:
curl -fsSL https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.sh | bash
```

Exactly the packs you name are installed, so run it again with other flags to add or remove packs. Without pack flags it
updates the ones you already have.

### Windows (PowerShell)
```powershell
irm https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.ps1 | iex
# with a theme:
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.ps1))) --theme orc
# without the gnome:
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.ps1))) --no-gnome
```

> Restart your editors after installing so the hooks load. Run again any time to switch theme or update.

---

## Install — Extension (VS Code / Cursor only)

Prefer the GUI? Grab the `.vsix` from the [latest Release](https://github.com/JohnHolz/cursor-startup-sound/releases):

- **VS Code:** Extensions → `…` → *Install from VSIX…* — or `code --install-extension wc3-sounds-2.0.0.vsix`
- **Cursor:** Extensions → `…` → *Install from VSIX…* — or `cursor --install-extension wc3-sounds-2.0.0.vsix`

Then choose your theme in Settings → search `wc3Sounds`:
`wc3Sounds.theme`, `wc3Sounds.enableStartup`, `wc3Sounds.enableShutdown`, `wc3Sounds.enableSend`.

---

## Uninstall

### Linux / macOS
```bash
curl -fsSL https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.sh | bash -s -- --uninstall
```
### Windows
```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/JohnHolz/cursor-startup-sound/main/install.ps1))) --uninstall
```

The uninstaller removes our hooks from `~/.claude/settings.json` and `~/.cursor/hooks.json` **without touching
your other hooks**, even ones you added inside the same entry as ours (via `python3`/`jq` on Unix, native JSON on Windows) and deletes `~/.copilot/hooks/wc3-sounds.json`.

---

## How it works

- **One script** — every hook calls `play.sh`. It works out the moment from `hook_event_name`, picks a random clip among
  the installed packs that have one for it, and plays it. It answers `{}` on stdout (editors parse hook output as JSON)
  except on `MessageDisplay`, where stdout would replace the text on screen, and on `PermissionRequest`, where it could
  answer the dialog for you.
- **Open / close** — CLI: a wrapper that plays sounds before and after launching Cursor. Extension: plays in `activate()`
  (`onStartupFinished`) and `deactivate()` (detached so it outlives the window).
- **Only one sound at a time** — messages, memory edits and compaction are background: they wait for silence. Every other
  moment is a voice and stops whatever is playing. When the turn ends, the voice has the last word: the background sound
  of that last message stays quiet. Background sounds play at most once every 3 s, and so does each of the moments that
  come in bursts (failures, subagents, permission dialogs).
- **Windows** — `install.ps1` installs `--wc3` and `--gnome`; choosing packs by flag is not there yet, and its hooks can't
  track playback, so there only the gnome's cooldown applies.
- **Audio players** — `afplay` (macOS), `paplay`/`aplay` (Linux), `Media.SoundPlayer` (Windows).

## Requirements

A system audio player (present by default on virtually all desktops) and, for the CLI's settings merge
(`~/.claude/settings.json`, `~/.cursor/hooks.json`), `python3` or `jq` on Linux/macOS (falls back to printing
manual steps if neither is present).

## Development

```bash
bash tests/lint-packs.sh          # checks every sound pack against RULES.md
bash tests/test-install.sh        # installs into a throwaway $HOME with fake players, feeds every editor's hook JSON
bash tests/test-install.sh --jq   # same, with python3 hidden so the jq merge path is exercised
```

## License

Code: MIT. Sound clips are Warcraft III assets © Blizzard Entertainment, Barony assets © Turning Wheel LLC and League of
Legends assets © Riot Games, included for personal use.
