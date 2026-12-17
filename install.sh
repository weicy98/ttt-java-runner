#!/usr/bin/env bash
# Install the run-java plugin for ttt.
#
#   ./install.sh                    # into ~/.config/ttt (or $TTT_CONFIG_DIR)
#   ./install.sh --config DIR       # into a specific ttt config dir
#   ./install.sh --with-cli         # also link bin/ttt-java into ~/.local/bin
#   ./install.sh --no-setup         # copy files only, do not touch settings.json
set -euo pipefail

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_dir="${TTT_CONFIG_DIR:-$HOME/.config/ttt}"
with_cli=0
run_setup=1

while [ $# -gt 0 ]; do
  case "$1" in
    --config) config_dir="$2"; shift 2 ;;
    --with-cli) with_cli=1; shift ;;
    --no-setup) run_setup=0; shift ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

dest="$config_dir/plugins/run-java"
mkdir -p "$dest/bin"

cp "$src/plugin.ttt.json" "$dest/plugin.ttt.json"
cp "$src/plugin.lua" "$dest/plugin.lua"
cp "$src/README.md" "$dest/README.md"
cp "$src/bin/ttt-java" "$dest/bin/ttt-java"
chmod +x "$dest/bin/ttt-java"

echo "installed plugin -> $dest"

if [ "$run_setup" -eq 1 ]; then
  "$dest/bin/ttt-java" setup --settings "$config_dir/settings.json" || true
fi

if [ "$with_cli" -eq 1 ]; then
  mkdir -p "$HOME/.local/bin"
  ln -sf "$dest/bin/ttt-java" "$HOME/.local/bin/ttt-java"
  echo "linked CLI      -> $HOME/.local/bin/ttt-java"
fi

cat <<EOF

next:
  1. restart ttt (or run "Plugins: Reload All")
  2. approve the plugin permissions once (commands, editor.read, fs.read,
     terminal.control, system.exec: ttt-java, settings)
  3. open a .java file: the status bar shows "Java ✓" when the language server is up
EOF