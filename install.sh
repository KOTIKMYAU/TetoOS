#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(realpath "$0")")"
case ${1:---help} in
  --install|--check) mode=$1 ;;
  *) echo 'bash install.sh --check     Проверить и собрать без установки
bash install.sh --install   Обновить Arch, поставить пакеты и перенести рабочий стол'
     exit 0 ;;
esac
[[ -f /etc/arch-release && $(uname -m) == x86_64 ]] || { echo 'Требуется Arch Linux x86_64.'; exit 1; }
(( EUID != 0 )) || { echo 'Запусти от обычного пользователя.'; exit 1; }
[[ $HOME =~ ^/[a-zA-Z0-9_./-]+$ && $HOME != / ]] || { echo 'Нестандартный путь HOME.'; exit 1; }
for var in XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME; do
 case "$var" in
 XDG_CONFIG_HOME) expected=$HOME/.config ;;
 XDG_DATA_HOME) expected=$HOME/.local/share ;;
 XDG_STATE_HOME) expected=$HOME/.local/state ;;
 esac
 [[ ${!var:-$expected} == "$expected" ]] || { echo "Нестандартный $var"; exit 1; }
done
mapfile -t packages < packages.txt
if [[ $mode == --install ]]; then
 [[ -z ${HYPRLAND_INSTANCE_SIGNATURE:-} ]] || { echo 'Выйди из Hyprland и запусти из TTY.'; exit 1; }
 echo 'Будут обновлены системные пакеты и заменены файлы рабочего стола с резервной копией.'
 sudo pacman -Syu --needed "${packages[@]}"
else
 pacman -T "${packages[@]}" || echo 'Выше перечислены недостающие зависимости. Сборка требует компилятора и Hyprland.'
fi
umask 077
stage=$(mktemp -d "$HOME/.archdesk-stage.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
cp -R payload/. "$stage/"
# Keep the deployed revision independent of subsequent pulls in the source tree.
revision=$(cat REVISION)
if [[ -e .git ]]; then
    revision=$(git rev-parse --verify HEAD)
fi
if [[ ! $revision =~ ^[0-9a-f]{40}$ ]]; then revision=unknown; fi
mkdir -p "$stage/.local/state/tetoos"
printf '%s\n' "$revision" > "$stage/.local/state/tetoos/revision"
python3 deploy.py prepare "$stage"
env HOME="$stage" XDG_DATA_HOME="$stage/.local/share" XDG_CACHE_HOME="$stage/.cache" \
 bash "$stage/.local/share/infinite-canvas/plugins/rebuild.sh" || {
 tail -30 "$stage/.cache/infinite-canvas-build.log"; exit 1; }
for p in canvaszoom doubleborder drawterm livedrag touchcanvas; do
 test -s "$stage/.local/share/infinite-canvas/lib/$p.so"
done
if [[ $mode == --check ]]; then
 echo 'Проверка сборки завершена. Рабочий стол не изменён.'
 exit 0
fi
python3 deploy.py apply "$stage"
systemctl --user daemon-reload || echo 'Службы обновятся при следующем входе.'
echo 'Войди в сеанс Hyprland. Параметры открываются по Win+H.'
