# dotfiles

chezmoi source for an Apple Silicon Mac and an NVIDIA DGX Spark (linux-arm64). One shared setup; macOS, Linux and NVIDIA parts are gated in place (`os = [...]` in the mise config, `.chezmoi.os` and `stat "/etc/dgx-release"` in templates, `.chezmoiignore`).

## Owners

| Scope | Resource | Owner |
|---|---|---|
| Shared | zsh, git, ssh, starship, uv | chezmoi, this repo |
| Spark | agent rules: `~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md` from `.chezmoitemplates/agents.md` (shared rules plus a DGX section). Not deployed on the Mac, where chezmoi would silently replace existing files; to adopt them there, fold your own rules into the template first, then drop the gate in `.chezmoiignore` | chezmoi, this repo |
| Shared | CLIs, runtimes, Codex, Python CLIs (`pypi:`) | mise: `.config/mise/config.toml`, `mise.lock` and `locks/` for both platforms |
| Shared | `python` on PATH | mise (`python = "3.14"`); never pruned, since venvs built on it point at its versioned path |
| Shared | project interpreters, venvs and dependencies | uv, `python-preference = "only-managed"`: never the OS's, Homebrew's or mise's Python |
| Shared | Claude Code, omp | their own installers in `~/.local/bin` (self-updating) |
| macOS | apps, native libraries, fonts, btop, eza | Homebrew: `Brewfile` |
| Linux | OS packages | apt, owner-initiated |
| NVIDIA | driver, CUDA, container toolkit, firmware, GPU runtime | NVIDIA's stack: [hosts/dgx-spark](hosts/dgx-spark/README.md) |
| Project | frameworks (PyTorch, JAX, vLLM, …), toolchains, build tools | the project: `pyproject.toml` + `uv.lock` (platform markers for MPS vs CUDA), its own `mise.toml`, or a container |
| Machine | secrets, `~/.ssh/config.d`, `*.local` overrides | never in the repo |

## Routine
- `mise run upgrade`: `mise self-update`, `chezmoi update` (its scripts run `mise install --locked` and `brew bundle` when the lock or Brewfile changed), and Homebrew on macOS. If chezmoi asks about a file that changed since it last wrote it, something else edited it: `d` shows the diff; keep the edit with `chezmoi re-add FILE` and commit it, or overwrite it.
- `mise run update` in the repo: moves every tool to the newest release at least 3 days old within its request, bumps the CI action pins, and stages `mise.lock` and `locks/`. Commit and push; the other machine picks it up on its next upgrade.
- `mise run doctor`: chezmoi drift, missing tools, Homebrew packages outside the Brewfile.
- Nothing removes old tool versions automatically: open shells, venvs and jobs may still use them. When none do, `mise prune --dry-run`, then `mise prune`. `uv cache prune` waits for running `uv` processes.
- `exec zsh` picks up new shell config.

## Bootstrap
- Mac: `sh -c "$(curl -fsSL https://raw.githubusercontent.com/indrajeetadityaroy9/dotfiles/main/bootstrap.sh)"`
- Spark: [hosts/dgx-spark](hosts/dgx-spark/README.md#setting-up-a-fresh-spark).

## Checks
`mise run check` (lint, lock check, template render, secret scan, `tests/regressions.sh`) runs in CI on both platforms. The pre-commit hook runs lint, render and a scan of staged changes.
