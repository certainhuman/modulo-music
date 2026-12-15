#!/bin/sh
# Adds Modulo to your applications, for you alone, with its icon: the
# desktop finds Modulo there to start it, and finds the icon for its
# windows by the entry's name, which is the windows' app id. Run it again
# after moving this folder. With --remove, takes them away again.
set -e

here=$(cd "$(dirname "$0")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
id=com.modulomusic.modulo
entry="$data/applications/$id.desktop"

if [ "$1" = "--remove" ]; then
  rm -f "$entry"
  find "$data/icons/hicolor" -path "*/apps/$id.*" -delete 2>/dev/null || true
  echo "Removed Modulo from your applications."
  exit 0
fi

(cd "$here/share" && find icons -name "$id.*") | while IFS= read -r icon; do
  mkdir -p "$data/$(dirname "$icon")"
  cp "$here/share/$icon" "$data/$icon"
done

# This folder's executable, quoted as a desktop entry quotes it.
executable=$(printf '%s' "$here/modulo" |
  sed -e 's/\\/\\\\\\\\/g' -e 's/["`$]/\\\\&/g')
mkdir -p "$data/applications"
while IFS= read -r line; do
  case $line in
    Exec=modulo) printf 'Exec="%s"\n' "$executable" ;;
    *) printf '%s\n' "$line" ;;
  esac
done <"$here/share/applications/$id.desktop" >"$entry"

echo "Added Modulo to your applications."
