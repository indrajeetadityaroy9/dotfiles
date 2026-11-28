# DGX Spark (GB10, aarch64, DGX OS / Ubuntu 24.04)

Second machine in this repo. The shared config (zsh, git, ssh, mise toolset) applies here unchanged. Linux-only and DGX-only parts are gated:
- **Runtime guards:** `$OSTYPE` in `dot_zshenv` and `dot_config/zsh/dot_zshrc`.
- **Template guards:** `.chezmoi.os` and `stat "/etc/dgx-release"` in `.chezmoiscripts/` and `dot_config/private_git/config.tmpl`.
- **Ignore rules:** `.chezmoiignore`.

**Headless:** it boots to `multi-user.target`, and the vendor desktop stack is installed but dormant. Remote access is SSH (`ssh.socket`) over Tailscale, with Tailscale SSH as a fallback. Private hosts go in `~/.ssh/config.d/*.conf`, which is never in the repo.

## Ownership map

| Layer | Owner | Manifest | Update |
|---|---|---|---|
| OS, kernel, NVIDIA driver, CUDA toolkit 13.0, firmware, Docker engine, nvidia-container-toolkit | apt (Ubuntu + NVIDIA dgx/spark/cuda/nvhpc repos, vendor pins) | vendor | owner-initiated: see "OS updates" |
| System services and apps | apt: tailscale; ghostty (PPA), kept only for the `xterm-ghostty` terminfo that SSH sessions from Ghostty need; earlyoom, sshfs, tree, TeX + pandoc | apt | with the OS updates |
| System Python 3.12 | apt only (dgx-dashboard needs python3-pip) | none | with the OS |
| mise | standalone `~/.local/bin/mise`, as on the Mac | none | `mise self-update` (inside `mise run upgrade`) |
| Developer CLIs and language runtimes | mise; shared toolset plus Linux-only codex, btop, eza and direnv | `.config/mise/config.toml` + `mise.lock` (both platforms) | `mise run update` in the repo, then `mise run upgrade` per machine |
| Python interpreter | mise (`python = "3.14"`), mirrored into uv by `mise sync python --uv`; uv is `only-managed` (`dot_config/uv/uv.toml`) | same | same |
| Python CLIs | mise `pypi:`: huggingface-hub, ipython, plus Linux-only py-spy, trafilatura and vulture | same, with `locks/pypi-*/uv.lock` | same |
| One-off Python libraries | `uv run --with <pkg>` (e.g. pymupdf4llm for PDF→Markdown) | ephemeral | n/a |
| GPU / PyTorch | NGC container via `/usr/local/bin/spark-torch` (source: `hosts/dgx-spark/spark-torch`) | image digest in the script | see "Bumping the NGC image" |
| Shell | the repo's zsh (`ZDOTDIR=~/.config/zsh`, starship, atuin, zoxide, plugins pinned in `.chezmoiexternal.toml`) | this repo | `chezmoi update` |
| Claude Code | native installer (`~/.local/share/claude/versions`) | none | self-updates |
| omp | standalone binary `~/.local/bin/omp` | none | manual (no package channel) |
| nvtop 3.3.2 | source build from `~/projects/nvtop` → `/usr/local/bin/nvtop` (apt has only 3.0.2) | git clone | `git pull && cmake --build build && sudo cmake --install build` (needs `libncurses-dev`) |
| Secrets | `~/.config/secrets/` (700/600); HF token in `~/.cache/huggingface/token` | never in the repo | n/a |

**DGX-only files** are installed by `.chezmoiscripts/run_onchange_after_40-dgx-spark.sh.tmpl` whenever they change. They are `spark-torch`, the journald cap (`journald-size.conf` → `/etc/systemd/journald.conf.d/size.conf`), and the agent rules (`agent-rules.md` → `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md`). omp probably reads the latter; that's inferred from its binary, not confirmed.

## Setting up a fresh Spark
1. **Install mise.** Use the Mac's `bootstrap.sh` method: `curl -fsSL https://mise.run | MISE_SELF_UPDATE_MINIMUM_RELEASE_AGE=3d sh`.
2. **Register the key on GitHub.** Run `gh auth refresh -s admin:public_key,admin:ssh_signing_key`, then `gh ssh-key add ~/.ssh/id_ed25519.pub --type authentication` and again with `--type signing`.
3. **Apply the repo.** Use the GitHub noreply email:

   ```sh
   mise exec chezmoi -- chezmoi init --apply --promptString "Git author name=…" --promptString "Git author email=…@users.noreply.github.com" https://github.com/indrajeetadityaroy9/dotfiles.git
   ```

## OS updates (owner-initiated; headless)
Either of NVIDIA's two documented paths:

1. **DGX Dashboard web UI.** Tunnel it with `ssh -L 11000:localhost:11000 <spark-host>`, then open http://localhost:11000. It reboots on its own.
2. **CLI fallback, run detached.** Run it as a systemd job, so a tailscale or ssh restart during the upgrade can't kill dpkg:

   ```sh
   sudo systemd-run --unit=dgx-os-update --collect \
     -p StandardOutput=append:/var/log/dgx-os-update.log -p StandardError=append:/var/log/dgx-os-update.log \
     /bin/bash -c 'export DEBIAN_FRONTEND=noninteractive; apt-get update && apt-get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -y dist-upgrade; fwupdmgr refresh --force; fwupdmgr upgrade -y --no-reboot-check'
   journalctl -fu dgx-os-update          # follow; reconnect if tailscale restarts
   cat /var/run/reboot-required          # then: sudo shutdown -r +1  (cancel: sudo shutdown -c)
   ```

SSH returns after a reboot through `ssh.socket` and Tailscale SSH.

## Bumping the NGC image (spark-torch)
Each image is about 25 GB, so never keep two.

1. `docker pull nvcr.io/nvidia/pytorch:<YY.MM>-py3`
2. Smoke-test it: `SPARK_TORCH_IMAGE=nvcr.io/nvidia/pytorch:<YY.MM>-py3 spark-torch python -c "import torch; x=torch.randn(4096,4096,device='cuda'); print(torch.__version__, torch.isfinite(x@x).all().item())"`
3. Pin it: look up the digest with `docker image inspect nvcr.io/nvidia/pytorch:<YY.MM>-py3 --format '{{index .RepoDigests 0}}'`, set `IMAGE=` in `hosts/dgx-spark/spark-torch`, commit, and run `chezmoi apply`. The DGX script installs it.
4. **Remove the old image:** `docker image rm nvcr.io/nvidia/pytorch:<old>-py3`, then `docker image prune`. Also remove `~/.local/share/spark-torch/pytorch-<old>-py3` (the old image's `pip --user` packages).

## Storage policies
- **journald** is capped at 500 MB (`journald-size.conf`).
- **snaps** keep only one previous revision (`sudo snap set system refresh.retain=2`).
- **apt** downloads are cleared with `sudo apt-get clean`, which is safe at any time.
- **Caches:** `mise run upgrade` prunes the uv cache and superseded mise tool versions.
- **Docker:** only the pinned NGC image is kept; check with `docker system df`.
