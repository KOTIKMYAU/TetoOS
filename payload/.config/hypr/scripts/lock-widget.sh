#!/bin/sh
case "$1" in
 cpu)
    sample() { awk 'NR==1 {printf "%.0f %.0f\n",$2+$3+$4+$5+$6+$7+$8+$9,$5+$6;exit}' /proc/stat; }
    set -- $(sample)
    sleep 0.3
    set -- "$@" $(sample)
    awk -v t="$(($3-$1))" -v i="$(($4-$2))" 'BEGIN{printf "%.0f%%",(t>0?100*(t-i)/t:0)}'
    ;;
 ram) awk '/^MemTotal:/{t=$2} /^MemAvailable:/{printf "%.0f%%",100*(1-$2/t)}' /proc/meminfo ;;
 disk) df -P / | awk 'NR==2{print $5}' ;;
 up) awk '{printf "%dч %02dм",$1/3600,($1%3600)/60}' /proc/uptime ;;
 sound) wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null | awk '/Volume/{v=sprintf("%.0f%%",$2*100);if(/MUTED/)v="Выкл"} END{print v?v:"—"}' ;;
 date) date '+%u %d %m' | awk 'BEGIN{split("Пн Вт Ср Чт Пт Сб Вс",d);split("января февраля марта апреля мая июня июля августа сентября октября ноября декабря",m)}{print d[$1] ", " $2+0 " " m[$3+0]}' ;;
 title|artist)
    value=$(playerctl metadata "xesam:$1" 2>/dev/null | head -1)
    if [ -z "$value" ]; then
        [ "$1" = title ] && echo 'Нет трека' || echo '—'
    else
        printf '%s' "$value" | awk '{print (length>23?substr($0,1,22)"…":$0)}' | sed 's/\&/\&amp;/g;s/</\&lt;/g;s/>/\&gt;/g'
    fi ;;
 play) [ "$(playerctl status 2>/dev/null)" = Playing ] && echo '' || echo '' ;;
esac
