#!/bin/sh
export DISPLAY=:0
# 自动找可用的 X 授权文件（不同会话可能是 cyz 的或 lightdm 的）
AUTH=""
for f in /home/cyz/.Xauthority /var/run/lightdm/root/:0; do
  if [ -r "$f" ] && XAUTHORITY="$f" xrandr >/dev/null 2>&1; then AUTH="$f"; break; fi
done
[ -z "$AUTH" ] && exit 0
export XAUTHORITY="$AUTH"
while true; do
  sleep 8
  CUR=$(xrandr 2>/dev/null | grep -E '^HDMI-1 connected' | grep -oE '[0-9]+x[0-9]+\+' | head -1 | tr -d '+')
  if [ -z "$CUR" ] || [ "$CUR" != "1920x1080" ]; then
    xrandr --output HDMI-1 --mode 1920x1080 --rate 60 >/dev/null 2>&1
  fi
done
