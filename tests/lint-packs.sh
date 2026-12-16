#!/bin/bash
# Checks every sound pack against RULES.md. No dependencies beyond a POSIX userland.
#
#   bash tests/lint-packs.sh [repo dir]     prints one line per problem; exit 1 if there is any
set -u
set -f   # pack files are data: never expand a * in them

REPO="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
MOMENTS=" $(sed -n 's/^MOMENTS="\(.*\)"$/\1/p' "$REPO/install.sh") "
MAX_BYTES=140000   # 3 s of 16-bit mono 22050 Hz is 132 300 bytes, plus room for the header and tags
PROBLEMS=0
problem() { echo "$1"; PROBLEMS=$((PROBLEMS + 1)); }
num() { od -An -tu"$3" -j"$2" -N"$3" "$1" | tr -d ' '; }   # num <file> <offset> <size>

[ "$MOMENTS" != "  " ] || problem "install.sh: could not find the MOMENTS list"

if [ -f "$REPO/RULES.md" ]; then
    for m in $MOMENTS; do grep -q "^| \`$m\` |" "$REPO/RULES.md" || problem "RULES.md: moment '$m' is not in the table"; done
fi

for dir in $(find "$REPO/sounds" -mindepth 1 -maxdepth 1 | sort); do
    pack="$(basename "$dir")"
    [ "$pack" = "packs.txt" ] && continue
    [ -d "$dir" ] || { problem "sounds/$pack: only pack folders belong in sounds/"; continue; }
    [[ "$pack" =~ ^[a-z0-9]+$ ]] || problem "sounds/$pack: the folder name is the flag, so only a-z and 0-9"
    case "$pack" in theme|uninstall|help) problem "sounds/$pack: --$pack is already an installer option" ;; esac
    [ -f "$dir/pack.txt" ] || { problem "sounds/$pack: no pack.txt"; continue; }

    used=" "; title=""
    while read -r keys clips || [ -n "$keys" ]; do
        case "$keys" in ''|'#'*) continue ;; title) title="$clips"; continue ;; esac
        [ -n "$clips" ] || problem "sounds/$pack/pack.txt: '$keys' has no clip (moments go together with commas, no spaces)"
        for m in ${keys//,/ }; do
            case "$MOMENTS" in *" $m "*) ;; *) problem "sounds/$pack/pack.txt: unknown moment '$m'" ;; esac
        done
        for clip in $clips; do
            case "$clip" in *'{theme}'*) files="${clip//\{theme\}/human} ${clip//\{theme\}/orc}" ;; *) files="$clip" ;; esac
            for f in $files; do
                [[ "$f" =~ ^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*\.wav$ ]] || problem "sounds/$pack/pack.txt: bad file name '$f'"
                [ -f "$dir/$f" ] || problem "sounds/$pack/$f: named in pack.txt but missing"
                used="$used$f "
            done
        done
    done < <(tr -d '\r' < "$dir/pack.txt")
    [ -n "$title" ] || problem "sounds/$pack/pack.txt: no title"

    while IFS= read -r file; do
        f="${file#"$dir"/}"
        [ "$f" = "pack.txt" ] && continue
        case "$used" in *" $f "*) ;; *) problem "sounds/$pack/$f: not used in pack.txt"; continue ;; esac
        if [ "$(head -c 4 "$file")" != "RIFF" ] || [ "$(num "$file" 20 2)" != 1 ] || [ "$(num "$file" 22 2)" != 1 ] \
            || [ "$(num "$file" 24 4)" != 22050 ] || [ "$(num "$file" 34 2)" != 16 ]; then
            problem "sounds/$pack/$f: must be WAV PCM, 16-bit, mono, 22050 Hz"
        fi
        [ "$(wc -c < "$file")" -le "$MAX_BYTES" ] || problem "sounds/$pack/$f: longer than 3 s"
    done < <(find "$dir" -type f | sort)

    if [ -f "$REPO/README.md" ]; then
        grep -q "^| \`--$pack\` |" "$REPO/README.md" || problem "README.md: --$pack is not in the table"
    fi
    grep -qx -- "$pack" "$REPO/sounds/packs.txt" || problem "sounds/packs.txt: $pack is missing, so the installer does not offer it"

    # No code per pack. The two default packs are named only where the defaults are set.
    case "$pack" in
        wc3|gnome) ;;
        *) grep -qwi -- "$pack" "$REPO/install.sh" && problem "install.sh: mentions the pack '$pack'; packs are data, see RULES.md" ;;
    esac
done

for pack in $(cat "$REPO/sounds/packs.txt"); do
    [ -d "$REPO/sounds/$pack" ] || problem "sounds/packs.txt: there is no sounds/$pack"
done

[ "$PROBLEMS" -eq 0 ]
