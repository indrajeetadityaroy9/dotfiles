#!/bin/sh
# Runs the `upgrade` task script from .config/mise/config.toml against a throwaway HOME,
# chezmoi source and git remote. mise, brew and apt are stubs that only log; chezmoi, git
# and zsh are real. Every run has stdin from /dev/null: a prompt would fail, not hang.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
script=$(MISE_GLOBAL_CONFIG_FILE="$repo/.config/mise/config.toml" mise -C "$repo" tasks info upgrade --json | jq -r '.run[0]')
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export T

home=$T/home
export HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_DATA_HOME="$home/.local/share" \
    XDG_STATE_HOME="$home/.local/state" XDG_CACHE_HOME="$home/.cache" \
    GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset ZDOTDIR
mkdir -p "$T/stubs" "$home"
cat >"$T/stubs/mise" <<'EOF'
#!/bin/sh
echo "mise $*" >>"$T/log"
case "$*" in
"install --locked") [ ! -e "$T/fail-install" ] ;;
"which chezmoi") command -v chezmoi ;;
"ls --prunable") cat "$T/prunable" 2>/dev/null || : ;;
esac
EOF
cat >"$T/stubs/brew" <<'EOF'
#!/bin/sh
echo "brew $*" >>"$T/log"
EOF
cat >"$T/stubs/apt" <<'EOF'
#!/bin/sh
echo "apt $*" >>"$T/log"
printf 'Listing...\npkg/noble 2 arm64 [upgradable from: 1]\n'
EOF
chmod +x "$T/stubs/"*
PATH="$T/stubs:$PATH"

# Remote with a managed rc file and an install script keyed to a lock file, as in the repo.
git init -q --bare "$T/remote.git"
git clone -q "$T/remote.git" "$T/work" 2>/dev/null
mkdir -p "$T/work/.chezmoiscripts"
echo lock >"$T/work/.chezmoiignore"
# Keep the host's /etc/zsh files out of the upgrade's zsh check: Ubuntu's zshrc runs compinit,
# which aborts on the CI runner's insecure directories. (The repo's .zshenv skips it too.)
echo 'unsetopt GLOBAL_RCS' >"$T/work/dot_zshenv"
cat >"$T/work/.chezmoiscripts/run_onchange_after_20-install.sh.tmpl" <<'EOF'
#!/bin/sh
# lock: {{ include "lock" | sha256sum }}
exec mise install --locked
EOF
push() { # rc-line lock-line: publish a new rc file and lock from "another machine"
    echo "$1" >"$T/work/dot_zshrc"
    echo "$2" >"$T/work/lock"
    git -C "$T/work" add -A && git -C "$T/work" commit -qm "$1" && git -C "$T/work" push -q origin HEAD 2>/dev/null
}
push '# v1' lock1
git clone -q "$T/remote.git" "$home/.local/share/chezmoi"
chezmoi apply </dev/null

fails=0
upgrade() { # expected exit status, test name
    : >"$T/log"
    set +e
    sh -c "$script" >"$T/out" 2>&1 </dev/null
    rc=$?
    set -e
    if [ "$rc" -eq "$1" ]; then return 0; fi
    echo "FAIL $2: exit $rc, expected $1"
    sed 's/^/  | /' "$T/out" "$T/log"
    fails=$((fails + 1))
    return 1
}
expect() { # test name, then a test(1) expression or command that must succeed
    name=$1
    shift
    "$@" || { echo "FAIL $name: $*"; sed 's/^/  | /' "$T/out" "$T/log"; fails=$((fails + 1)); }
}
# shellcheck disable=SC2329 # called through expect and eval
logged() { grep -q "$1" "$T/log"; }
head_of() { git -C "$home/.local/share/chezmoi" rev-parse HEAD; }

# 1. Incoming change, nothing local: pulled, applied, tools installed, nothing pruned.
push '# v2' lock2
if upgrade 0 incoming; then
    expect incoming [ "$(cat "$home/.zshrc")" = '# v2' ]
    expect incoming logged 'mise install --locked$'
    expect "self-update before install" [ "$(grep -n -e self-update -e 'install --locked$' "$T/log" | head -1 | cut -d: -f2)" = 'mise self-update --yes' ]
    expect "no prune" eval '! logged prune'
fi

# 2. Rerun with nothing new: succeeds and installs nothing.
if upgrade 0 rerun; then
    expect "rerun installs nothing" eval "! logged 'install --locked\$'"
fi

# 3. A managed file edited locally (as the uv installer did to .zshrc): stop before
#    self-update or pull, keep the edit, name the file.
# shellcheck disable=SC2016 # the line the installer wrote, unexpanded
echo '. "$HOME/.local/bin/env"' >>"$home/.zshrc"
push '# v3' lock3
before=$(head_of)
if upgrade 1 conflict; then
    expect "conflict names file" grep -q '\.zshrc' "$T/out"
    expect "conflict keeps edit" grep -q 'local/bin/env' "$home/.zshrc"
    expect "conflict changes nothing" [ "$(head_of)" = "$before" ]
    expect "conflict stops first" eval '! logged self-update'
fi
chezmoi apply --force "$home/.zshrc" </dev/null # the owner drops the edit
if upgrade 0 resolved; then
    expect resolved [ "$(cat "$home/.zshrc")" = '# v3' ]
fi

# 4. Tool install fails (network, checksum): exit non-zero, skip the steps after it;
#    a rerun once it works installs and succeeds.
push '# v4' lock4
touch "$T/fail-install"
if upgrade 1 "install fails"; then
    expect "install fails, stops" eval '! logged apt && ! logged brew'
fi
rm "$T/fail-install"
if upgrade 0 "rerun after failure"; then
    expect "rerun after failure installs" logged 'mise install --locked$'
fi

# 5. Superseded versions are reported, never removed.
echo 'starship  1.27.0' >"$T/prunable"
if upgrade 0 prunable; then
    expect "prunable reported" grep -q '1 superseded' "$T/out"
    expect "prunable kept" eval '! logged "mise prune"'
fi

[ "$fails" -eq 0 ] && echo "tests/upgrade.sh: ok"
exit "$fails"
