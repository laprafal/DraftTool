#!/usr/bin/env bash
set -euo pipefail

command -v git >/dev/null
command -v cygpath >/dev/null
test -n "$APPDATA"
root="$(cd -- "$(dirname -- "$0")" && pwd -P)"
plugins="$(cygpath -u "$APPDATA")/SketchUp/SketchUp 2026/SketchUp/Plugins"
bash_exe="$(cygpath -m /usr/bin/bash.exe)"
test -f /usr/bin/bash.exe
mkdir -p -- "$plugins"
printf '%s\n' "$(cygpath -m "$root")" > "$plugins/drafttool_dev_path.txt"
printf '%s\n' "$bash_exe" > "$plugins/drafttool_dev_bash.txt"
cp -- "$root/dev/drafttool_dev.rb" "$plugins/drafttool_dev.rb"
printf '%s\n' "DraftTool DEV installed." "Git Bash: $bash_exe" "Repo: $root"
