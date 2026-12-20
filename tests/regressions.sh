#!/bin/sh
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
upgrade=$(mise -C "$repo" tasks info upgrade --json | jq -r '.run[0]')
starship=$(command -v starship)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
fail() { echo "FAIL $1"; printf '%s\n' "${2-}" | sed 's/^/  | /'; fails=$((fails + 1)); }

zhome=$T/zsh
mkdir -p "$zhome/.config/zsh" "$T/v1" "$T/shims"
cp "$repo/dot_zshenv" "$zhome/.zshenv"
cp "$repo/dot_config/zsh/dot_zprofile" "$zhome/.config/zsh/.zprofile"
cp "$repo/dot_config/zsh/dot_zshrc" "$zhome/.config/zsh/.zshrc"
zsh_in() {
    p=$1
    shift
    (cd "$T" && env -i HOME="$zhome" TERM=xterm-256color PATH="$p" zsh "$@" 2>&1 </dev/null)
}
out=$(zsh_in /usr/bin:/bin -ilc true) || fail "zsh without optional tools exits non-zero" "$out"
[ -z "$out" ] || fail "zsh without optional tools prints" "$out"
ln -s "$starship" "$T/v1/starship"
ln -s "$starship" "$T/shims/starship"
out=$(zsh_in "$T/v1:$T/shims:/usr/bin:/bin" -ic "rm -r '$T/v1'; print -rP -- \"\$PROMPT\"") || :
case $out in
*'no such file'* | *'not found'* | *ERROR* | '') fail "prompt after starship was pruned" "$out" ;;
esac

export HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_DATA_HOME="$T/home/.local/share" \
    XDG_STATE_HOME="$T/home/.local/state" XDG_CACHE_HOME="$T/home/.cache" GIT_CONFIG_NOSYSTEM=1 \
    GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$T/stubs" "$HOME"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "${0##*/} $*" >>"%s/log"\n' "$T" >"$T/stubs/mise"
cp "$T/stubs/mise" "$T/stubs/brew"
chmod +x "$T/stubs/mise" "$T/stubs/brew"
PATH="$T/stubs:$PATH"
git init -q --bare "$T/remote.git"
git clone -q "$T/remote.git" "$T/work" 2>/dev/null
publish() {
    echo "$1" >"$T/work/dot_zshrc"
    git -C "$T/work" add -A && git -C "$T/work" commit -qm "$1" && git -C "$T/work" push -q origin HEAD 2>/dev/null
}
publish v1
git clone -q "$T/remote.git" "$HOME/.local/share/chezmoi"
chezmoi apply </dev/null
upgrade() { : >"$T/log"; perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' sh -o errexit -c "$upgrade" >"$T/out" 2>&1 </dev/null; }

publish v2
upgrade || fail "upgrade" "$(cat "$T/out")"
[ "$(cat "$HOME/.zshrc")" = v2 ] || fail "upgrade did not apply" "$(cat "$T/out")"
! grep -q prune "$T/log" || fail "upgrade pruned" "$(cat "$T/log")"

echo 'local edit' >>"$HOME/.zshrc"
publish v3
! upgrade || fail "upgrade succeeded over a local edit" "$(cat "$T/out")"
grep -q 'local edit' "$HOME/.zshrc" || fail "local edit overwritten" "$(cat "$T/out")"
! grep -q '^brew' "$T/log" || fail "steps after chezmoi ran" "$(cat "$T/log")"

[ "$fails" -eq 0 ] && echo "tests/regressions.sh: ok"
exit "$fails"
