#!/usr/bin/env bash
# Copy fullup into ~/.local and ~/.config. Needs no root and enables nothing.
# Existing files in ~/.config/fullup are kept.
set -euo pipefail

src=$(dirname "$(readlink -f "$0")")
bin="$HOME/.local/bin"
data="${XDG_DATA_HOME:-$HOME/.local/share}/fullup"
config="${XDG_CONFIG_HOME:-$HOME/.config}"

for name in fullup clean-system; do
  if [[ -e $bin/$name ]] && ! cmp -s "$src/bin/$name" "$bin/$name"; then
    cp -a "$bin/$name" "$bin/$name.bak"
    echo "kept your old $bin/$name as $name.bak"
  fi
done

install -Dm755 -t "$bin" "$src"/bin/*
install -Dm644 -t "$data/lib" "$src"/lib/*
install -Dm755 -t "$data/shims" "$src"/shims/*
install -Dm644 -t "$config/systemd/user" "$src"/systemd/*
mkdir -p "$config/fullup/hooks/post-success.d"
for file in "$src"/config/*; do
  target="$config/fullup/$(basename "$file")"
  [[ -e $target ]] || install -m644 "$file" "$target"
done

echo "Installed. Try: fullup --dry-run"
echo "To be asked every two weeks: fullup --install-schedule"
