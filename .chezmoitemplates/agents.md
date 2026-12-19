# Machine rules

Dotfiles, toolchains and these rules come from the chezmoi repo at `~/.local/share/chezmoi` (its README.md has the ownership map). Each resource has one owner; never add a second channel.

- **Tools:** mise. A project's tools and runtimes go in its own `mise.toml` (`mise use <tool>`); global ones only through the dotfiles repo. No `curl | sh` installers, no binaries dropped into `~/.local/bin`, no installer editing shell rc files.
- **Python:** uv. Projects: `uv add`, `uv sync`, `uv run` (pyproject.toml + uv.lock, `.venv` in the project). One-off: `uv run --with <pkg>`, or PEP 723 metadata with `uv run --script`. CLIs: `uvx <tool>`; to keep one, `uv tool install` (this machine) or `pypi:<tool>` in the dotfiles repo (both machines). Never `pip install` into an interpreter, `python -m venv`, pipx, or the OS's python3 for your own code.
- **Search and inspect:** `rg`, `fd`, `jq`, `yq`; issues, PRs and CI logs with `gh`.
- **Dotfiles:** change the repo (`chezmoi edit`, or edit there and `chezmoi apply`), never the deployed file, and run `mise run check` there before committing. Never commit hostnames, IPs, absolute home paths or secrets.
- **Secrets:** read only when needed; never print, log or commit them.
- **Upgrades:** `mise run upgrade` belongs to the owner. If chezmoi says a file changed since it last wrote it, report that; never overwrite the file.
- **PATH:** `bash -c` without a profile lacks it; call `~/.local/bin/mise` or `~/.local/share/mise/shims/<tool>`.
{{- if stat "/etc/dgx-release" }}

## DGX Spark (GB10, aarch64, DGX OS)
- **GPU, PyTorch, CUDA:** `spark-torch <cmd>` (NGC container pinned by digest; the repo's `hosts/dgx-spark/README.md`). Never install torch or CUDA wheels into host Python, and never change host CUDA, drivers, apt sources or firmware.
- **System Python** (`/usr/bin/python3`) belongs to apt and the DGX tools.
- **OS, driver, CUDA and firmware updates:** only when the owner asks, by the README's procedure.
- **Docker cleanup:** `docker container prune`, `docker image prune`, `docker builder prune`; never `docker system prune -a` or `docker image prune -a` (every image looks unused).
{{- end }}
