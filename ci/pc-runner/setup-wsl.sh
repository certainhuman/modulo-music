#!/usr/bin/env bash
# Sets up "pc-wsl", the release PC's runner in WSL's Ubuntu 24.04: the tests,
# the server image, the Linux app and the release itself run on it. See
# docs/releasing.md.
#
# setup-windows.ps1 runs this with a registration token. By hand, from WSL:
#
#   bash setup-wsl.sh <owner/repo> <registration token>
#
# where the token comes from `gh api -X POST repos/<owner/repo>/actions/runners/registration-token --jq .token`.
# Running it again installs what is missing and leaves a registered runner as it is.
set -euo pipefail

repo="${1:?usage: setup-wsl.sh <owner/repo> <registration token>}"
token="${2:?usage: setup-wsl.sh <owner/repo> <registration token>}"

runner_version=2.338.2
runner_sha256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40
# Outside anyone's home, and with a home of its own for its jobs, so that the
# runs' logs, which anyone can read once the repository is public, name no
# one: every path in them is under /srv/ghr.
root=/srv/ghr
dir="$root/runner"
home="$root/home"

# What the jobs need and can't install themselves, having no sudo: the Linux
# app's build tools and libraries, ffmpeg for the server's tests, gh for the
# release, and what flutter-action finds and unpacks Flutter with (jq too).
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  build-essential clang lld cmake ninja-build pkg-config \
  libgtk-3-dev libmpv-dev libsecret-1-dev liblzma-dev \
  ffmpeg gh ca-certificates curl git jq unzip xz-utils zip

# The server image is built with Docker Engine, which is not installed here.
if ! docker info >/dev/null 2>&1; then
  echo "Docker Engine is missing, or $USER can't use it. Install it as" >&2
  echo "https://docs.docker.com/engine/install/ubuntu/ says, then run" >&2
  echo "'sudo usermod -aG docker $USER', restart WSL and run this again." >&2
  exit 1
fi

if [ ! -d "$root" ]; then
  sudo mkdir -p "$root"
  sudo chown "$(id -u):$(id -g)" "$root"
fi
mkdir -p "$home"

# Each job's "Machine name" is the distribution's hostname, which is the
# PC's own unless /etc/wsl.conf says otherwise. Takes effect once WSL
# restarts (wsl --terminate Ubuntu-24.04), for everything in it.
if ! grep -q '^hostname *= *pc-wsl' /etc/wsl.conf 2>/dev/null; then
  if grep -q '^\[network\]' /etc/wsl.conf 2>/dev/null; then
    sudo sed -i -e '/^hostname *=/d' -e '/^\[network\]/a hostname = pc-wsl' /etc/wsl.conf
  else
    printf '\n[network]\nhostname = pc-wsl\n' | sudo tee -a /etc/wsl.conf >/dev/null
  fi
  echo "WSL's hostname will be pc-wsl once WSL restarts: wsl --terminate Ubuntu-24.04." >&2
fi

# rustup, which the workflow installs the stable toolchain with, in the jobs'
# home.
if [ ! -x "$home/.cargo/bin/rustup" ]; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
    | HOME="$home" CARGO_HOME="$home/.cargo" RUSTUP_HOME="$home/.rustup" \
      sh -s -- -y --profile minimal --default-toolchain stable --no-modify-path
fi

if [ ! -f "$dir/.runner" ]; then
  mkdir -p "$dir"
  cd "$dir"
  curl -fsSL -o runner.tar.gz \
    "https://github.com/actions/runner/releases/download/v$runner_version/actions-runner-linux-x64-$runner_version.tar.gz"
  echo "$runner_sha256  runner.tar.gz" | sha256sum --check --strict -
  tar -xzf runner.tar.gz
  rm runner.tar.gz
  # Only its own label: no "self-hosted" or "Linux", which old workflows ask
  # for, so that nothing but this repository's release jobs reaches it.
  ./config.sh --unattended --replace \
    --url "https://github.com/$repo" --token "$token" \
    --name pc-wsl --labels modulo-pc-wsl --no-default-labels \
    --work _work
fi

# The jobs' home, and their PATH: Linux's own, without the Windows folders
# WSL appends, whose Flutter, Java and the like would otherwise be found, and
# some of which can't be searched, so that a program that isn't there is
# "permission denied" rather than "not found". In .env, which the runner
# reads when it starts (.path is read only when it runs as a service).
path="$home/.cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
{ grep -v -E '^(PATH|HOME)=' "$dir/.env" 2>/dev/null || true; echo "HOME=$home"; echo "PATH=$path"; } > "$dir/.env.new"
mv "$dir/.env.new" "$dir/.env"
rm -f "$dir/.path"

echo "The WSL runner is set up in $dir."
