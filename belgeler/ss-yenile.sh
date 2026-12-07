#!/bin/sh
# skillshare herdr panelinin (v0.37.1) bir yenilemede çalıştırdığı komutlar
SS=${SKILLSHARE:-skillshare}
for c in "list --all" "diff" "mcp list" "plugin list" "hooks list" "extras list" "extras memory list" "status"; do $SS $c --json >/dev/null 2>&1; done
sh -c 'cd "$1" || exit 0; top=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0; cd "$top"; git status --porcelain=v1 --branch --untracked-files=all' _ $HOME/.config/skillshare/skills >/dev/null 2>&1
exit 0
