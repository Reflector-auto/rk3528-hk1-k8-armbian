#!/bin/sh
export DISPLAY=:0
for t in 10 20 40 70 120; do
  sleep "$t"
  AUTH=""
  for f in /home/cyz/.Xauthority /var/run/lightdm/root/:0; do
    if [ -r "$f" ] && XAUTHORITY="$f" xrandr >/dev/null 2>&1; then AUTH="$f"; break; fi
  done
  [ -n "$AUTH" ] && XAUTHORITY="$AUTH" xrandr --output HDMI-1 --mode 1920x1080 --rate 60 >/dev/null 2>&1
done
exit 0
