#!/bin/sh
# The repo's zsh startup files in a throwaway HOME: zsh starts silently with or without
# the optional tools, and an open shell's starship prompt survives the removal of the
# binary it started with (2026-12-19: mise upgraded starship and pruned the old version,
# and every prompt redraw failed with "no such file or directory").
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
starship=$(command -v starship)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
home=$T/home
mkdir -p "$home/.config/zsh" "$T/v1" "$T/fallback"
cp "$repo/dot_zshenv" "$home/.zshenv"
cp "$repo/dot_config/zsh/dot_zprofile" "$home/.config/zsh/.zprofile"
cp "$repo/dot_config/zsh/dot_zshrc" "$home/.config/zsh/.zshrc"

fails=0
zsh_in() { # PATH, then zsh's arguments; prints everything zsh writes
    p=$1
    shift
    (cd "$T" && env -i HOME="$home" TERM=xterm-256color PATH="$p" zsh "$@" 2>&1 </dev/null)
}
expect_silent() { # test name, output
    [ -z "$2" ] || { echo "FAIL $1:"; printf '%s\n' "$2" | sed 's/^/  | /'; fails=$((fails + 1)); }
}

# No optional tools: login, interactive and plain `zsh -c` print nothing.
expect_silent "interactive login, no tools" "$(zsh_in /usr/bin:/bin -ilc exit)"
expect_silent "zsh -c, no tools" "$(zsh_in /usr/bin:/bin -c exit)"

# starship found in a versioned directory (as mise activate puts it on PATH) with a stable
# fallback later on PATH (mise's shims). Remove the versioned one inside the running shell,
# then expand the prompt the way the next redraw does.
ln -s "$starship" "$T/v1/starship"
ln -s "$starship" "$T/fallback/starship"
out=$(zsh_in "$T/v1:$T/fallback:/usr/bin:/bin" -ic "rm -r -- '$T/v1'; print -rP -- \"\$PROMPT\"")
case $out in
*'no such file'* | *'not found'* | *ERROR* | '')
    echo "FAIL prompt after starship removal:"
    printf '%s\n' "$out" | sed 's/^/  | /'
    fails=$((fails + 1))
    ;;
esac

[ "$fails" -eq 0 ] && echo "tests/shell.sh: ok"
exit "$fails"
