#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(realpath "$0")")"
gh auth status --hostname github.com >/dev/null 2>&1 || gh auth login --hostname github.com --web --git-protocol https
owner=$(gh api user --jq .login)
repo="$owner/ArchDesk"
url="https://github.com/$repo.git"
if git remote get-url origin >/dev/null 2>&1; then
 [[ $(git remote get-url origin) == "$url" ]] || { echo 'Проверь origin'; exit 1; }
else
 gh repo create "$repo" --private --description 'Arch Linux · Hyprland · Quickshell · Waybar'
 git remote add origin "$url"
fi
[[ $(gh repo view "$repo" --json visibility --jq .visibility) == PRIVATE ]] || exit 1
git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push -u origin main
echo "https://github.com/$repo"
