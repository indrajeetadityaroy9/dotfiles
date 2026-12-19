# Machine rules (DGX Spark, aarch64, DGX OS / Ubuntu 24.04)

Package management has exactly one owner per layer. Follow it; never add a second channel.

| Need | Use | Never |
|---|---|---|
| Python library for a one-off script | `uv run --with <pkg> python script.py` (or PEP 723 inline deps + `uv run --script`) | `pip install`, `sudo pip`, `--break-system-packages`, `pip install --user` on the host |
| Python CLI tool | `mise use -g pypi:<pkg>` (locked in mise.lock, built on mise's Python) | `uv tool install`, pipx, root pip, ad-hoc venvs in `~` |
| Python interpreter | projects and venvs: uv's own interpreters (`only-managed`, fetched on demand); plain `python` on PATH: mise (`python = "3.14"`) | the distro's `/usr/bin/python3` for your own code, `python -m venv` or pipx on mise's python (they pin its versioned path), pyenv |
| Python project deps | `uv add` / `uv sync` inside the project (pyproject + uv.lock) | requirements files without a lock, `uv pip install` into system Python |
| Any other CLI or language toolchain (go, rust, node, jq, …) | `mise use -g <tool>` (global) or `mise use <tool>` (project) | apt for dev CLIs, `curl \| sh` installers, binaries dropped into `~/.local/bin` or `/usr/local/bin` |
| GPU / PyTorch / CUDA work | `spark-torch <cmd>` (NGC container, pinned by digest) | installing torch/CUDA wheels into host Python, changing host CUDA |
| Docker cleanup | `docker container prune`, `docker image prune`, `docker builder prune` | `docker system prune -a`, `docker image prune -a` (`spark-torch` containers are `--rm`, so every image looks unused and all of them would be deleted) |
| OS, driver, CUDA toolkit, firmware updates | Owner-initiated only (run it only when the owner asks). Headless: Dashboard web UI via an SSH tunnel to port 11000, or the detached CLI procedure in the dotfiles repo's `hosts/dgx-spark/README.md` "OS updates" | running `apt upgrade` in the foreground over SSH (a tailscale restart can kill dpkg mid-run), editing `/etc/apt`, adding repos/PPAs, `apt install` of nvidia-*/cuda-*/linux-* |

- System Python (`/usr/bin/python3`) belongs to apt and the DGX tools. Do not install anything into it; scripts that need apt's python3-* modules call `/usr/bin/python3` explicitly.
- mise itself is the standalone binary `~/.local/bin/mise` (the one sanctioned exception to the `~/.local/bin` rule), updated by `mise run upgrade`.
- Updating: `mise run upgrade` on this machine (mise self-update, pull, `chezmoi apply`, locked install; it deletes nothing). If it stops on files edited outside chezmoi, report them to the owner; never force them. Tool versions are advanced in the dotfiles repo (`mise run update` there, which stages `mise.lock` and `locks/`; commit, push), never by editing `mise.lock` by hand.
- Secrets live in `~/.config/secrets/` (mode 600). Read them only when needed; never print, log, or commit them.
- PATH is set in `~/.zshenv` / `~/.profile`. In `bash -c` (no profile), call tools by absolute path: `~/.local/bin/mise`, `~/.local/share/mise/shims/<tool>`.
- Dotfiles: chezmoi, source in `~/.local/share/chezmoi` (public GitHub repo shared with a Mac). Edit with `chezmoi edit` / `chezmoi re-add`; never commit hostnames, IPs, absolute home paths, or secrets (gitleaks runs in the pre-commit hook and CI). The ownership map is `hosts/dgx-spark/README.md` in that repo.
