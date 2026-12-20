# DGX Spark (GB10, aarch64, DGX OS / Ubuntu 24.04)

The NVIDIA-specific part of the repo; the shared setup and its owners are in the [README](../../README.md). The Spark gets these through template guards (`stat "/etc/dgx-release"`): `.chezmoiscripts/run_onchange_after_40-dgx-spark.sh.tmpl` installs `spark-torch` and the journald cap whenever they change, and the agent rules gain a DGX section.

**Headless:** it boots to `multi-user.target`, and the vendor desktop stack is installed but dormant. Remote access is SSH (`ssh.socket`) over Tailscale, with Tailscale SSH as a fallback. Private hosts go in `~/.ssh/config.d/*.conf`, which is never in the repo.

## Owners on this machine

| Layer | Owner | Update |
|---|---|---|
| OS, kernel, NVIDIA driver, CUDA toolkit 13.0, firmware, Docker engine, nvidia-container-toolkit | apt (Ubuntu + NVIDIA dgx/spark/cuda/nvhpc repos, vendor pins) | owner-initiated: see "OS updates" |
| GPU devices for containers (CDI) | the toolkit's `nvidia-cdi-refresh`, which rewrites `/var/run/cdi/nvidia.yaml` at boot and on driver changes. Never add a generated spec to `/etc/cdi`: a stale one there once pointed at the wrong device node | automatic |
| CUDA on PATH | NVIDIA's `/etc/profile.d/nv_paths.sh`, which only bash login shells read; the shared zsh setup leaves CUDA out. A project that compiles CUDA on the host sets `CUDA_HOME` and `PATH` in its own `mise.toml` `[env]` | with the OS |
| System services and apps | apt: tailscale; ghostty (PPA), kept only for the `xterm-ghostty` terminfo that SSH sessions from Ghostty need; earlyoom, sshfs, tree, TeX + pandoc | with the OS updates |
| System Python 3.12 | apt only (dgx-dashboard needs python3-pip) | with the OS |
| GPU / PyTorch | NGC container via `/usr/local/bin/spark-torch` (source: `hosts/dgx-spark/spark-torch`, pinned by digest). `pip install --user` inside it is shared by everything run on that image; a project's own dependencies go in its venv (`uv venv --system-site-packages` inside the container keeps the image's torch) or its own image | see "Bumping the NGC image" |
| GPU apps on other NGC images | their own project, run through `spark-torch` with `SPARK_TORCH_IMAGE`; currently `deepseek-ocr2-spark:<YY.MM>` for the pdf-to-markdown skill, in `~/deepseek-ocr2-spark`: the NGC vLLM image rebuilt as a ~6 GB layer on the pinned PyTorch image | the project's `setup.sh --rebuild`, with every spark-torch bump |
| nvtop 3.3.2 | source build from `~/projects/nvtop` → `/usr/local/bin/nvtop` (apt has only 3.0.2) | `git pull && cmake --build build && sudo cmake --install build` (needs `libncurses-dev`) |
| Secrets | `~/.config/secrets/` (700/600); HF token in `~/.cache/huggingface/token` | never in the repo |

`mise run upgrade` touches none of these.

## Setting up a fresh Spark
1. **Install mise.** Use the Mac's `bootstrap.sh` method: `curl -fsSL https://mise.run | MISE_SELF_UPDATE_MINIMUM_RELEASE_AGE=3d sh`.
2. **Register the key on GitHub.** Run `gh auth refresh -s admin:public_key,admin:ssh_signing_key`, then `gh ssh-key add ~/.ssh/id_ed25519.pub --type authentication` and again with `--type signing`.
3. **Apply the repo.** Use the GitHub noreply email:

   ```sh
   mise exec chezmoi -- chezmoi init --apply --promptString "Git author name=…" --promptString "Git author email=…@users.noreply.github.com" https://github.com/indrajeetadityaroy9/dotfiles.git
   ```
4. **Opt out of reporting and X11 forwarding.** Stop NVIDIA telemetry, Ubuntu's automatic crash reports and its news fetch, and turn off X11 forwarding. The DGX Dashboard's analytics switch can show the wrong state, so the service state is what counts.

   ```sh
   sudo systemctl disable --now nvidia-dgx-telemetry apport-autoreport.path apport-autoreport.timer motd-news.timer
   ubuntu-report -f send no
   printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\nX11Forwarding no\n' | sudo tee /etc/ssh/sshd_config.d/00-hardening.conf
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
3. Pin it: look up the digest with `docker image inspect nvcr.io/nvidia/pytorch:<YY.MM>-py3 --format '{{index .RepoDigests 0}}'`, set `IMAGE=` in `hosts/dgx-spark/spark-torch` with the tag kept in front of the digest (`nvcr.io/nvidia/pytorch:<YY.MM>-py3@sha256:…`; `spark-torch` tags the image from it), commit, and run `chezmoi apply`. The DGX script installs it.
4. **Rebuild images layered on it:** the OCR image is built on this exact PyTorch image. Set both pins in `~/deepseek-ocr2-spark/Dockerfile` to the new release and run its `setup.sh --rebuild` (see that project's README, "Image").
5. **Remove the old image:** `docker image rm nvcr.io/nvidia/pytorch:<old>-py3`. Also remove `~/.local/share/spark-torch/pytorch-<old>-py3` (the old image's `pip --user` packages).

`spark-torch` keeps the pinned image tagged as `nvcr.io/nvidia/pytorch:<YY.MM>-py3`, pulling it first if it is missing. This matters because Docker treats an image pulled only by digest as dangling, and `docker image prune` deletes it (verified on Docker 29.6).

## Storage policies
- **journald** is capped at 500 MB (`journald-size.conf`).
- **snaps** keep only one previous revision (`sudo snap set system refresh.retain=2`).
- **apt** downloads are cleared with `sudo apt-get clean`, which is safe at any time.
- **Tool versions and caches:** see the README's "Routine" section.
- **Hugging Face cache:** the OCR model (`~/deepseek-ocr2-spark/versions.env`) is downloaded by commit, so `hf cache prune` treats it as detached and deletes it. Remove other repos with `hf cache rm`; `~/deepseek-ocr2-spark/setup.sh` re-downloads the model if it goes missing.
- **Docker:** keep the pinned NGC image (about 25 GB) and the images built on it, currently the OCR image (about 6 GB more). Containers, volumes and build cache can stay while a project uses them. Never run `docker system prune -a` or `docker image prune -a`: `spark-torch` removes its containers on exit, so both images always look unused.
