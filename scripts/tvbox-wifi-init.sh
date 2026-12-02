#!/bin/sh
# RK3528 的 SDIO 控制器首次 probe 时芯片还没准备好，需要 rebind 一次才能枚举出 WiFi
sleep 10
D=/sys/bus/platform/drivers/dwmmc_rockchip
if [ ! -d /sys/class/net/wlan0 ] && [ -e "$D/ffc20000.mmc" ]; then
  echo ffc20000.mmc > "$D/unbind" 2>/dev/null
  sleep 2
  echo ffc20000.mmc > "$D/bind" 2>/dev/null
  sleep 6
fi
for i in 1 2 3 4 5 6 7 8 9 10; do
  [ -d /sys/class/net/wlan0 ] && break
  sleep 3
done
ip link set wlan0 up 2>/dev/null
exit 0
