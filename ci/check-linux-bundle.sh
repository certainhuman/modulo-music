#!/usr/bin/env bash
# Checks the Linux app's bundle, given as the only argument, before it is
# released, against the oldest system it is said to run on, RHEL 9
# (docs/install.md): that nothing in it needs a newer glibc than 2.34, or
# a newer libstdc++ than GCC 11's (a function a library only uses where
# glibc has it, a weak reference, doesn't count); and that it starts on
# AlmaLinux 9 with only a desktop's libraries, and loads its own libmpv.
set -euo pipefail

bundle=$(cd "$1" && pwd)
# As ci/libmpv-linux.sh's.
image=almalinux:9@sha256:02df05719ef287ebd0df0a1eedb9172a00bd70703aed7b25660e426b8e0d6047

if [ ! -f "$bundle/lib/libmpv.so.2" ]; then
  echo "::error::The bundle has no lib/libmpv.so.2."
  exit 1
fi

newer=0
while IFS= read -r -d '' file; do
  head -c 4 "$file" | grep -q $'\x7fELF' || continue
  # Each version it needs: hash, flags (0x02 for weak), index, name.
  while read -r library version; do
    oldest=$([ "$library" = GLIBC ] && echo 2.34 || echo 3.4.29)
    if [ "$(printf '%s\n%s\n' "$version" "$oldest" | sort -V | tail -n 1)" != "$oldest" ]; then
      symbols=$(objdump -T "$file" | awk -v v="${library}_$version" '$0 ~ "\\(" v "\\)" {print $NF}' | sort -u | tr '\n' ' ')
      echo "::error::${file#"$bundle"/} needs $library $version, for $symbols"
      newer=1
    fi
  done < <(objdump -p "$file" |
    awk '$2 == "0x00" && $4 ~ /^GLIBC(XX)?_[0-9]/ {split($4, v, "_"); print v[1], v[2]}')
done < <(find "$bundle" -type f -print0)
[ "$newer" = 0 ] || exit 1

# GTK 3, OpenGL ES, the sound system's libraries and a virtual screen, as
# a desktop would have them, and no mpv.
docker run --rm --pull missing -v "$bundle:/app:ro" "$image" bash -c '
  set -e
  dnf -y -q install gtk3 mesa-libEGL libglvnd-gles pulseaudio-libs alsa-lib \
    xorg-x11-server-Xvfb procps-ng >/dev/null
  Xvfb :99 >/dev/null 2>&1 &
  sleep 2
  DISPLAY=:99 /app/modulo >/tmp/modulo.log 2>&1 &
  sleep 20
  if ! pid=$(pgrep -x modulo); then
    echo "::error::Modulo quit as it started on AlmaLinux 9:"
    cat /tmp/modulo.log
    exit 1
  fi
  if ! grep -q /app/lib/libmpv.so.2 "/proc/$pid/maps"; then
    echo "::error::Modulo did not load its libmpv on AlmaLinux 9."
    exit 1
  fi
  echo "Modulo started on AlmaLinux 9 and loaded its libmpv."
'
