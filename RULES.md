# Rules

These apply to every change in this repo, made by a person or by an agent. `tests/lint-packs.sh` and
`tests/test-install.sh` check most of them, and run on every pull request.

## 1. One sound pack = one folder = one flag

`sounds/lol/` is installed with `--lol`, `sounds/wc3/` with `--wc3`, `sounds/gnome/` with `--gnome`. Flags add up:

```bash
install.sh --wc3 --lol --gnome
```

- The folder name is the flag: lowercase letters and digits only.
- **No code per pack.** A pack gets no flag, variable, hook map or script of its own in `install.sh`. The only names
  there are the defaults, `wc3` and `gnome`. If a pack needs something the installer can't do, add it for every pack
  (see rule 4).
- **No default choice.** The installer asks which packs to install. Where nobody can answer (a script, an AI agent) it prints
  the questions and installs nothing.
- No `--no-<pack>` flags. Leaving the flag out is enough: exactly the packs named are installed.
  (`--no-gnome` is older than this rule and stays only for compatibility.)

## 2. `pack.txt` says what plays when

```
# sounds/lol/pack.txt
title          League of Legends
send,subagent  rammus_ok.wav
pr             yasuo_sorye_ge_ton.wav
error          singed_death.wav
```

One line per sound: the moments, joined by commas without spaces, then one or more clips. Several clips for a moment,
in one pack or across the installed packs, means a random one each time. `{theme}` in a file name becomes the value of
`--theme` (`orc` or `human`); only `wc3` uses it.

| Moment | When |
|---|---|
| `startup` | the editor opens, or a Claude Code session starts |
| `shutdown` | the editor closes |
| `send` | you send the AI a message |
| `done` | the AI finished its answer |
| `waiting` | Claude Code stopped on a question, a plan to approve or a permission |
| `subagent` | the AI handed work to another agent |
| `pr` | a pull request was opened |
| `error` | a tool failed, or an error ended the answer |
| `message` | the AI finished a message in the middle of its work (VS Code: every tool call) |
| `memory` | the AI edited its memory, a plan, or its instructions (`CLAUDE.md`, `AGENTS.md`, Cursor rules) |
| `compact` | the context was compacted |

## 3. Clips

- WAV, PCM 16-bit, mono, 22050 Hz, 3 seconds at most. To convert:
  `ffmpeg -i in.mp3 -ac 1 -ar 22050 -c:a pcm_s16le -t 3 out.wav`
- File names: letters, digits, `_` and `-`.
- Every `.wav` in the folder is used in `pack.txt`, and every clip in `pack.txt` exists.

## 4. Only one sound at a time

All sounds go through the one script the installer generates, `play.sh`. Never add another player script.

- `message`, `memory` and `compact` are background: they wait for silence, and stay quiet when the turn has just ended.
- Every other moment is a voice: it stops whatever is playing.
- The rank belongs to the moment, never to the pack.

A new moment needs a line in `EVENTS` and a name in `MOMENTS` (`install.sh`), its detection in `play.sh`, a row in the
table above, and tests.

## 5. Leave the user's files alone

In `~/.claude/settings.json`, `~/.cursor/hooks.json` and VS Code's settings, change only what is ours. A file that can't
be parsed is left untouched, and the installer prints what to add by hand.

## Adding a pack

1. Create `sounds/<name>/` with the clips and `pack.txt`.
2. Run `bash tests/lint-packs.sh`.
3. Try it: `WC3_REPO_URL="file://$PWD" bash install.sh --<name>`
4. Run `bash tests/test-install.sh` and `bash tests/test-install.sh --jq`. Both must pass.
5. Add its name to `sounds/packs.txt`, which the installer offers from, and a row to the table in `README.md`. Then open
   a pull request.

Merge pull requests with a **merge commit**, not squash, so every author keeps their commits.

Windows (`install.ps1`) does not choose packs by flag yet: it installs `wc3` and `gnome`.
