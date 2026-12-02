# RK3528 / HK1 RBOX K8 刷机与移植交底

> 面向：接手的 agent（目标是给这块板子移植 OpenHarmony）
> 时间：2026-12-02
> 编写：本次刷机全程实测记录，**只写验证过的事实**，未验证的会明确标注

---

## 0. 一句话结论

这块盒子（RK3528 / 4GB / 32GB）**没有任何官方 OpenHarmony BSP**，主线 Linux 对 RK3528 的支持只到"能启动 UART"，**显示、WiFi、蓝牙、USB 第二口全部依赖 Rockchip 厂商内核（6.1.x）+ 厂商 DTB**。想移植 OH，最现实的起点是把本次已经调通的 **ophub rk35xx 6.1.174 内核 + 我们打的 DTB** 当作"硬件描述与驱动来源"，而不是从主线内核出发。

---

## 1. 硬件事实（全部实测）

| 项 | 值 | 证据来源 |
|---|---|---|
| 型号 | **HK1 RBOX K8**（用户明确纠正过：不是 K8S） | 用户口述；DTB 里的 K8S 只是 ophub 板型名 |
| OEM 型号 | **DQ08 Pro**（同固件包同时标注） | 原厂固件包文件名 `RK3528_DC_DQ08_Pro_Multi_WIFI_13` |
| SoC | **Rockchip RK3528** | `/proc/device-tree/compatible` |
| CPU | 4× Cortex-A53 | 内核启动日志 |
| RAM | 4GB（可用 3905MB） | `free -m` |
| 存储 | eMMC 32GB（Android 在用）+ TF 卡 64GB（实为 58.2GiB） | `lsblk` |
| GPU | **Mali-450**（lima 驱动，仅 GLES2 / GL2.1） | `dmesg: lima ff700000.gpu: pp0/pp1 mali450` |
| 有线网 | stmmac（`ethernet@ffbd0000`），千兆 | `eth0` 正常 DHCP |
| WiFi/BT | **Broadcom BCM4335/1 组合芯片**（SDIO，非 UART） | `brcmfmac: using brcm/brcmfmac4335-sdio for chip BCM4335/1` |
| WiFi 模块可能变体 | 厂商固件里是 **AP6275P**（devid 0x449d / boardtype 0x08ed） | 原厂固件包解出的 NVRAM |
| 调试串口 | **UART @ 0xff9f0000**，`console=ttyFIQ0`，115200 | evb3 DTB 的 bootargs |
| 显示输出 | 1× HDMI（dw-hdmi）+ 1× 模拟 TV（tve，**必须禁用**） | `/sys/class/drm` |
| USB | 2 个 A 口：① EHCI/OHCI `ff100000`/`ff140000`；② **OTG dwc3 `fe500000`（默认没启用）** | DTB + `lsusb` |
| 音频 | ① HDMI（**无声，已知坏**）② 模拟 codec `rk3528acodec` ③ SPDIF ④ PDM 麦克风阵列 | `/proc/asound/cards` |

### 1.1 硬件身份的一个重要歧义（必须知道）

- 内核 `brcmfmac` 从 SDIO 读到芯片 ID = **BCM4335**
- 但 evb3 厂商 DTB 写 `wifi_chip_type = "ap6275p"`，原厂固件包里也只有 **AP6275P** 的 NVRAM

→ 结论：**这块板子的无线模块有两种可能批次**（AP6335/BCM4335 与 AP6275P/BCM43752 同属一个封装系列），当前这颗实测是 4335。移植时若换模块，NVRAM 必须跟着换。

---

## 2. 当前系统状态（可直接沿用/参考）

```
发行版    : Armbian OS 26.11.0 noble (Ubuntu 24.04 基础)
内核      : 6.1.174-rk35xx-ophub      ← 关键，见 §4
DTB       : rockchip/rk3528-evb3-host.dtb   ← 我们打的补丁版，见 §4.2
overlays  : （空）
根文件系统: TF 卡 /dev/mmcblk0p2，58GB，用 6.3GB
eMMC      : /dev/mmcblk2，Android 原样保留，未改动
桌面      : MATE 1.26 + Plank dock（顶部面板已删除）
输入法    : fcitx5 + 拼音（需 fcitx5-frontend-all）
网络      : 有线 DHCP 192.168.1.18；WiFi 未通（见 §8）
远程      : SSH root/****；Samba 共享 \\192.168.1.18\共享（<user>/****）
```

### 2.1 远程访问方式（接手后直接用）

```bash
# 主机指纹（新刷的系统是这个，注意与旧系统不同）
SHA256:<YOUR_BOX_HOSTKEY>

plink -ssh -batch -pw **** -hostkey SHA256:<YOUR_BOX_HOSTKEY> \
      -m <本地脚本.sh> root@192.168.1.18
```

> **重要经验**：复杂命令不要直接写在 plink 参数里（PowerShell/bash 双层引号会吃掉变量），
> 一律写成 `.sh` 文件用 `-m` 传。截图/传文件走 `scrot` + `systemd-run python3 -m http.server`。

---

## 3. 启动链与分区布局

### 3.1 启动链

```
BootROM → eMMC 上的 u-boot（Android 的）→ 优先探测 TF 卡 /boot
        → Armbian 的 boot.cmd（读 armbianEnv.txt → 加载 Image/uInitrd/dtb）
```

**关键点**：方案的根基是 **TF 卡优先启动**，eMMC 里的 Android 分区一个字节都没动，拔卡即回 Android。移植 OH 时同样建议保持这个隔离策略。

### 3.2 eMMC 分区侦察结果（想从 Android 挖固件必须知道）

```
mmcblk2 (29.1G)
├─ p1..p9      4M~384M，魔数多为 0（稀疏/未识别，非标准 ext4/EROFS）
├─ p10         1.4G ext4 → 内容是 backup/ backup_stage/ recovery
├─ p11          16M ext4 → apex/ bootstat/ gsi/ ...
├─ p12          1M
├─ p13         3G **全零**（不是 super，别浪费时间）
└─ p14        24.2G ext4 → **Android 的 /data**（里面才有 system/ vendor/ 子目录）
```

**教训**：这块板子的 Android 不是常见的 `super` 动态分区布局，`/vendor` 找不到独立可挂载分区。想要原厂 WiFi 校准文件，**别去挖 eMMC，直接下原厂固件包**（见 §12）。

---

## 4. 内核与 DTB —— 整件事的核心

### 4.1 三套 DTB 的实测差异（选错就少一块功能）

| DTB | VOP2 | HDMI | SDIO1(WiFi) | USB OTG | 结论 |
|---|---|---|---|---|---|
| `rk3528-hk1-rbox-k8s.dtb`（ophub 默认） | ❌ | ❌ | ✅ | ❌ | **headless 定制**，无 `/dev/dri`，但 WiFi 能枚举 |
| `rk3528-evb3-lp4x-v10.dtb` | ✅ | ✅ | ❌ | ❌(otg 模式) | **有显示**，但 SDIO 控制器没配 pinctrl/power-domain |
| `rk3528-evb3-host.dtb`（我们打的补丁） | ✅ | ✅ | ❌ | ✅ | 当前使用；显示 + 第二 USB 口可用 |

> **为什么不能“两个都要”**：把 evb3 的显示节点移植进 hk1 DTB 需要重算大量 phandle（时钟/复位/pinctrl 跨 DTB 编号不同），风险极高。反过来给 evb3 补 SDIO 我们试过（见 §8），控制器能 probe 但枚举不到芯片，因为 evb3 的 `wireless-wlan` 电源时序按 AP6275P 配置，与实际 BCM4335 不匹配。

### 4.2 我们打的 DTB 补丁（`rk3528-evb3-host.dtb`）

从 `rk3528-evb3-lp4x-v10.dtb` 反编译后做了 **3 处修改**，重新编译：

```dts
/* ① 禁用模拟 TV 输出：它是"第二块屏幕/黑白条纹"的根源 */
tve@ff880000 { status = "disabled"; };

/* ② USB OTG 口改成 host 模式（否则没有 ID 引脚信号，永远不供电不枚举） */
usbdrd/dwc3@fe500000 {
    dr_mode = "host";          /* 原值为 "otg" */
    maximum-speed = "high-speed";
};

/* ③ OTG 口 5V 供电常开（该口 VBUS 由 GPIO 控制，默认是关的） */
vcc5v0-otg-regulator {
    regulator-always-on;       /* 新增 */
};
```

**编译与安装（注意 `/boot/dtb` 是符号链接，必须写到真实路径）**：

```bash
dtc -I dtb -O dts -o /root/evb3.dts /boot/dtb/rockchip/rk3528-evb3-lp4x-v10.dtb
# ...用 sed 改上面三处...
dtc -I dts -O dtb -o /tmp/evb3-host.dtb /root/evb3.dts     # 有大量 warning，正常
REAL=$(readlink -f /boot/dtb/rockchip)
cp /tmp/evb3-host.dtb "$REAL/rk3528-evb3-host.dtb"

sed -i 's|^fdtfile=.*|fdtfile=rockchip/rk3528-evb3-host.dtb|' /boot/armbianEnv.txt
sed -i 's|^overlays=.*|overlays=|' /boot/armbianEnv.txt
```

> ⚠️ **DTB overlay 不要堆叠**：我们同时挂 `tvnoff` 和 `usbhost` 两个 dtbo 时，U-Boot **整组应用失败并回退到基础 DTB**，导致连"禁 TV"都失效，现象是 TV-1 又冒出来且 `dr_mode` 仍是 otg。**结论：多个改动一律直接改 DTB 文件，不要用多 overlay。**

### 4.3 换内核的标准流程

```bash
# 1. 下内核（ophub，rk35xx 分支，86MB，约 7 分钟）
curl -L -o deb-6.1.174.tar.gz \
  https://github.com/ophub/kernel/releases/download/kernel_rk35xx/deb-6.1.174.tar.gz

# 2. 解开装（linux-image + linux-dtb-rockchip64）
tar xzf deb-6.1.174.tar.gz -C ext
dpkg -i ext/deb-6.1.174/linux-image_6.1.174-1-rk35xx-ophub_arm64.deb \
        ext/deb-6.1.174/linux-dtb-rockchip64_6.1.174-1-rk35xx-ophub_arm64.deb
# 装完 /boot/Image、/boot/uInitrd 会自动指向新内核
```

### 4.4 为什么必须是这个内核（对 OH 移植最关键的一条）

| 内核 | `rockchipdrm.ko` 里有 `rk3528` 匹配串吗 | 结果 |
|---|---|---|
| ophub **stable 6.18.66** | **没有**（VOP2 编译进去了但 OF 匹配表无 rk3528） | 无 `/dev/dri`，黑屏 |
| ophub **rk35xx 6.1.174** | **有** | VOP2 + dw-hdmi 正常，1080p 可输出 |

**给 OH 移植者的建议**：OH 若要用 Linux 内核，直接以这份 6.1.174 的 `rockchip` 分支驱动集为基线（`drivers/gpu/drm/rockchip`、`drivers/phy/rockchip`、`drivers/mmc/host/dw_mmc*`、`drivers/net/ethernet/stmicro/stmmac`、`drivers/usb/dwc3`、`sound/soc/rockchip`），不要从 Linux 主线拉。

---

## 5. 显示（VOP2 + dw-hdmi）实战结论

### 5.1 驱动的硬行为（绕不过去）

```
HPD → 读 EDID → 有 EDID 才输出画面
```

- **没有 EDID = 完全不输出**，`/sys/class/drm/card0-HDMI-A-1/status` 为 `disconnected`
- **强制模式参数有害**：`video=HDMI-A-1:1920x1080@60` 会让驱动更早判定 disconnected，画面彻底消失（实测验证过，别再用）
- **`echo detect > status` 会阻塞卡死**：DDC 不通时写这个 sysfs 会让内核调用挂住（我们因此把整个系统卡死过几次）

### 5.2 便携屏的坑（这是"黑屏"的真正原因，100% 物理层）

用户那块便携屏：
- EDID 首选模式是 **2256×1504 / 60Hz（非标准时序）**
- 按它输出时**右侧出现黑白横条纹**
- **必须锁 1920×1080@60**
- 它的 HDMI 一侧经常因为供电不足导致 DDC 读失败（`dwhdmi: ddc read failed` 每秒一次）→ 盒子判 disconnected → 黑屏
- **解决办法：便携屏独立 USB 供电 + 拔插 HDMI**，跟软件无关

### 5.3 我们做的兜底（可复用）

```bash
# 看门狗：每 8 秒检查，模式为空或不是 1080p 就强制改回
/usr/local/bin/tvbox-hdmi-watch.sh   → tvbox-hdmi-watch.service
# 开机多次重试（只调 xrandr，绝不碰 status 文件）
/usr/local/bin/tvbox-hdmi-boot.sh    → tvbox-hdmi-boot.service
```

关键注意点：
- X 会话的 Xauth 必须是 **`/var/run/lightdm/root/:0`**，`/home/<user>/.Xauthority` 无效
- MATE/XFCE/KDE 都会把分辨率推回 2256×1504，需要各自钉死（MATE: `~/.config/monitors.xml`；KDE: `kscreen-doctor output.HDMI-1.mode.74`）

---

## 6. 音频

| 设备 | 状态 |
|---|---|
| `card0 rockchiphdmi` | **无声**（RK3528 + 这套内核的已知问题，改不了） |
| `card1 rk3528acodec`（3.5mm 耳机口） | **可用**，但需要两件事：①默认 sink 设为 acodec ②`DAC LEFT/RIGHT LINEOUT` 拉到 30/30 |
| `card3 ROCKCHIPSPDIF` | 默认被 PulseAudio 选为输出（**这就是"插耳机没声音"的原因**） |

```bash
# 修复耳机口的完整命令
pactl set-default-sink alsa_output.platform-acodec-sound.stereo-fallback
amixer -c 1 sset 'DAC LEFT LINEOUT' 30 unmute
amixer -c 1 sset 'DAC RIGHT LINEOUT' 30 unmute
```

（`card1` 只有这两个音量控件，没有 "Headphone Switch" 之类的路由开关。）

---

## 7. USB：为什么"另一个口"是坏的（已修好）

### 7.1 根因

第二个 USB A 口接的是 **OTG 控制器 `fe500000`（dwc3）**，厂商 DTB 里 `dr_mode = "otg"`，而板上**没有 ID 引脚信号**，所以控制器永远停在 device 模式：

```
gpio-145 (vcc5v0-otg-regulator) out lo    ← 5V 供电关着
dr_mode = "otg"                            ← 等 ID 信号，永远等不到
```

### 7.2 修复后（当前状态）

```
dr_mode: host
gpio-145 (vcc5v0-otg-regulator) out hi     ← 供电开
xhci-hcd: new USB bus registered, bus 3 / bus 4
usb3 = xHCI 480Mbps, usb4 = xHCI 5000Mbps（USB3 超高速通道）
```

现在系统里 4 条 USB 总线：`usb1` OHCI(12M)、`usb2` EHCI(480M)、`usb3`/`usb4` xHCI。

> **对 OH 移植的影响**：OH 的 USB HAL 需要同时处理 EHCI/OHCI（老口）和 dwc3-xhci（新口），dwc3 侧的 `dr_mode` 必须写死在 DTS 里为 `host`。

---

## 8. WiFi / 蓝牙（**WiFi 已解决：5GHz 正常、2.4GHz 不行**；蓝牙仍未解决）

### 8.1 WiFi

**硬件链路是通的**（这点已确凿）：

```
SDIO 主机：mmc@ffc20000（sdio1）
枚举到：mmc1:0001:1/2/3
驱动：brcmfmac → wlan0（MAC cc:3a:61:de:41:93）
固件：BCM4335/1 wl0 Mar 24 2013 ver 6.30.171.24.20（B0）
扫描：正常，能扫到 10+ 个热点、有真实信号强度
```

**卡在关联**：

```
wlan0: Event ASSOC_REJECT (12) received
wlan0: CTRL-EVENT-ASSOC-REJECT bssid=00:00:00:00:00:00 status_code=16
```

`bssid` 全 0 说明**拒绝是本地固件发的，不是 AP 发的**。已排除的方向：

| 尝试 | 结果 |
|---|---|
| 换 DTB（hk1 原厂 DTB） | 一样失败 → **与 DTB 无关** |
| 换加密参数（WPA1/WPA2、TKIP/CCMP、关 HT） | 一样失败 |
| 管制域 `iw reg set CN` | 无效 |
| 换 NVRAM（Murata Type-XJ / Videostrong KII Pro） | 这两个文件其实是**同一个文件（硬链接）**，换不了 |

**剩余假设（按可能性排序）**：
1. **NVRAM 板级参数不匹配**（当前是 Murata Type-XJ 通用参数，不是这块板子的）
2. 固件版本与模块批次不匹配（4335 有 A0/B0/C0 三版，`.hcd` 都有，`.bin` 只有 B0）
3. 该模块其实是 AP6275P，需要 43752 系固件（见 §1.1 的歧义）

**已挖到的关键素材**：原厂固件包里有 `AP6275P_NVRAM_V1.1_20200702.txt`，已提取到
`D:\DSH\dsh\_work\fw\AP6275P_NVRAM.txt`（6764 字节，boardtype=0x08ed, devid=0x449d）。

**下一步建议**：把 `2-再刷我super分区.zip` 里的 `super.img` 用 `lpunpack` 解开，列出 `/vendor/etc/wifi/` 与 `/vendor/etc/firmware/` 的**全部**文件，取与 BCM4335 对应的 NVRAM + `.bin` + `clm_blob` 三件套一起替换（单独换 NVRAM 已证明无效）。

### 8.1.1 ✅ WiFi 最终结论（2026-12-02 15:00 实测解决）

**结论：WiFi 是好的，之前的问题是「2.4GHz 频段不行」，5GHz 完全正常。**

原来我们一直在 `MyAP`（**2.4GHz，信道 8**）上反复测试，所以一直看到 `ASSOC_REJECT status 16`。换到 5GHz 后一次成功：

```
手机热点 MyPhone-Hotspot      → 5745MHz 连上，IP 172.20.10.8，ping 通
家用 AP  MyAP-5G     → 5200MHz 连上，IP 192.168.1.19，-31dBm，ping 10.8ms
2.4GHz  MyAP         → 仍然 ASSOC_REJECT status 16（本地固件拒绝）
```

**为什么之前连 evb3 DTB 下也看不到 wlan0**：因为当前用的 `rk3528-evb3-host.dtb` 里 `mmc@ffc20000`（SDIO1）是 `disabled` 的。**必须给它补上这组属性**（已加入 DTB，这是 WiFi 能用的前提）：

```dts
mmc@ffc20000 {
    status = "okay";
    bus-width = <0x04>;
    non-removable;
    cap-sd-highspeed;
    cap-sdio-irq;
    keep-power-in-suspend;
    disable-wp;
    pinctrl-names = "default";
    pinctrl-0 = <0x19b 0x19c 0x19d>;   /* sdio1-bus4 / clk / cmd */
    power-domains = <0x2b 0x08>;       /* ← 缺这个控制器 probe 不了 */
};
```

**第二个必要条件：开机必须 rebind 一次 SDIO**（首次 probe 时芯片未就绪，枚举不到）：

```bash
echo ffc20000.mmc > /sys/bus/platform/drivers/dwmmc_rockchip/unbind
sleep 2
echo ffc20000.mmc > /sys/bus/platform/drivers/dwmmc_rockchip/bind
```

已做成 `tvbox-wifi-init.service`（开机 10 秒后自动执行，enabled）。

**NetworkManager 连接配置**（中文 SSID 必须用 keyfile 写，不能用 `nmcli ... connect` 传参）：

```ini
# /etc/NetworkManager/system-connections/myap5g.nmconnection  (chmod 600)
[connection]
id=myap5g
type=wifi
interface-name=wlan0
autoconnect=true
autoconnect-priority=100
[wifi]
mode=infrastructure
ssid=MyAPMyAPMyAP-5G
[wifi-security]
key-mgmt=wpa-psk
psk=<YOUR_WIFI_PASSWORD>
[ipv4]
method=auto
```

> **剩余问题**：2.4GHz 为什么不行还没查清。可能是 NVRAM 的 2.4G 信道/速率表配置问题（当前 NVRAM 是 Murata Type-XJ 通用参数）。`iw dev wlan0 scan` 能看到 2.4G 的 AP，但关联被本地固件拒绝。若后续要修，方向同 §8.1 的 NVRAM 替换。

### 8.2 蓝牙

```
hci0: Type: Primary  Bus: SDIO        ← 和 WiFi 同一颗芯片、同一条 SDIO 总线
BD Address: 00:00:00:00:00:00
hciconfig hci0 up → Input/output error (5)      ← 固件加载失败
```

根因：**ophub 内核没有编 AIC/BCM 的 SDIO BT 驱动**（`CONFIG_BT_HCIAIC is not set`，只有 USB 版 `aic8800_btusb.ko`）。虽然 `/lib/firmware/brcm/` 里 `BCM4335A0/B0/C0.hcd` 都在，但内核没有对应的 HCI 传输层能把它推给芯片。

> 移植建议：OH 的蓝牙栈（`//foundation/communication/bluetooth`）需要自定义 HDF HCI 传输（SDIO 而非 UART/TTY），这是明确的开发工作量，不是配置问题。

---

## 9. 给 OpenHarmony 移植者的具体建议

### 9.1 先认清现实（三件事会卡住）

1. **没有官方 BSP**。OpenHarmony 官方标准系统的板级补丁只覆盖 rk3568，社区 `openharmony-rockchip` 覆盖 3288/3326/3399/3566，**RK3528 不在列**。主线 DT 2024-08 才进初始版本，只有 UART 控制台。
2. **GPU 没有驱动**。Mali-450 在 OH 侧没有对应图形栈（lima 也不在 OH 里），**只能软件渲染**，UI 会明显卡。
3. **WiFi 固件还没搞定**（见 §8.1），OH 的网络栈即使通了也拿不到 WiFi。

### 9.2 推荐路线（按投入产出排序）

**阶段 0：串口打通（1 天，必须先做）**

- 调试串口：**UART @ `0xff9f0000`，115200，console=ttyFIQ0**
- DTB bootargs 参考：`earlycon=uart8250,mmio32,0xff9f0000 console=ttyFIQ0`
- 目标：能看到 U-Boot 输出、能改 bootargs、能确认 dtb 是否被正确传递

**阶段 1：让 OH 的内核跑起来（1-2 周）**

- 基线选 **ophub rk35xx 6.1.174 的 `rockchip` 分支**（不是主线，理由见 §4.4）
- DTS 直接反编译我们打的 `rk3528-evb3-host.dtb` 作为起点，必须保留 §4.2 的三处补丁
- 最小系统：串口 console + eMMC/TF 挂载 + 网络（stmmac）

**阶段 2：显示（最关键、也最容易卡）**

- OH 的显示框架走 HDF Display，底层可以是 DRM 或 fbdev
- 内核侧需要 `rockchip-drm` + `dw-hdmi` + `inno-hdmi-phy` 全部编进内核（**注意：必须是 6.1.174 这份，6.18 的 VOP2 匹配表里没有 rk3528**）
- 兜底方案：用 `CONFIG_DRM_FBDEV_EMULATION` 走 fbdev，绕过 OH 的 DRM 适配
- **务必保留 `tve@ff880000` 禁用**，否则 OH 会多出一个 720×576 的 TV 输出设备（我们在 Linux 下就是这个坑）

**阶段 3：输入 / 音频 / USB**

- 输入：`evdev` 直通即可（X11 下也验证过 2.4G 键鼠正常）
- 音频：走 `rk3528acodec`（simple-card），ALSA 层可用；**HDMI 音频是坏的，别指望**
- USB：EHCI/OHCI + dwc3 两种控制器，dwc3 必须 `dr_mode="host"` 且 VBUS regulator 常开

**阶段 4：WiFi/蓝牙（高风险）**

- 先把 §8.1 的 NVRAM 问题解决（在 Linux 下验证能连上），再考虑往 OH 移
- OH 的 WiFi HAL 需要 `wpa_supplicant` + 厂商驱动适配层，工作量大

### 9.3 明确不建议做的事

| 别做 | 原因 |
|---|---|
| 从 Linux 主线内核开始 | 主线无 rk3528 的 VOP2/dw-hdmi 匹配，做完发现黑屏 |
| 用 hk1 原厂 DTB 做显示 | 它是 headless 的，没有 vop/hdmi 节点 |
| 用多个 DTB overlay 叠加改动 | U-Boot 会整组回退，实测连累已生效的 overlay |
| 指望 Mali-450 硬件加速 | OH 无对应栈 |
| 从 eMMC 里挖 Android 固件 | 分区布局非标准（见 §3.2），浪费时间 |

---

## 10. 踩坑清单（给 agent 的避雷指南，含工具技巧）

### 10.1 系统/内核类

| 坑 | 现象 | 解法 |
|---|---|---|
| 内核选错 | 无 `/dev/dri`，黑屏 | 必须 rk35xx 6.1.174，见 §4.4 |
| 多 overlay 叠加 | 全部 overlay 失效并回退 | 改 DTB 文件本身 |
| `video=` 强制模式 | HDMI 判 disconnected，彻底没画面 | 别用 |
| 写 `status=detect` | **内核阻塞卡死** | 任何脚本都别碰这个文件 |
| `/boot/dtb` 是软链 | dtc 写的文件"消失" | `readlink -f` 取真实路径再写 |

### 10.2 网络/包管理类

| 坑 | 现象 | 解法 |
|---|---|---|
| `apt-get update` 被 timeout 截断 | 索引不全，`apt-cache` 查不到 xfce4/fcitx5 等 | 别用短超时；验证 `ls /var/lib/apt/lists | wc -l` |
| Ubuntu 24.04 的 chromium/firefox 是 snap 壳 | 下载龟速 | 换 falkon/epiphany，或用官方 deb |
| `50apt-file.conf` 强制下 Contents 索引 | update 卡 5 分钟+ | 改名禁用后 17 秒 |
| `apt autoremove` 删掉面板依赖 | MATE 面板报「载入 BriskMenu 出错」 | 补装 `mate-menu` + `mate-indicator-applet` |
| Ubuntu 24.04 无 `brisk-menu` 包 | 面板缺应用菜单 | 用 `mate-menu`，并把 applet-iid 改成 `MateMenuAppletFactory::MateMenuApplet` |

### 10.3 shell/工具类

| 坑 | 现象 | 解法 |
|---|---|---|
| `pkill -f 关键词` | **把执行它的 bash 自己杀了**（脚本正文含关键词） | 用 `pkill -x 进程名`；或用变量拼接 `A=mate; B=panel; pkill -f "$A-$B"` |
| `pkill -x` 名称超 15 字符 | 匹配不到（`matchbox-keyboard`） | 用 `-f` + 变量拼接 |
| 复杂命令直接塞 plink 参数 | PowerShell/bash 双层引号吃掉变量 | 一律写 `.sh` 用 `plink -m` |
| `nohup ... &` 在 plink 会话里 | 会话结束进程被杀 | 用 `systemd-run --unit=xxx` |
| 从局域网下载截图/文件 | 没 scp | `scrot` + `systemd-run python3 -m http.server` + PC 端 curl |

### 10.4 桌面类

| 坑 | 现象 | 解法 |
|---|---|---|
| MATE 会话默认语言被 AccountsService 锁定 | 登录界面选 MATE 却进 KDE | 改 `/var/lib/AccountsService/users/<user>` 的 `XSession=` |
| 厂商 lightdm 配置互相抢会话 | `user-session` 被覆盖 | 改名 `/usr/share/lightdm/lightdm.conf.d/40-kde-*.conf` 等 |
| MATE 面板"删不掉" | 清空配置后自己又长出来 | 从 `org.mate.session required-components-list` 移除 `panel` |
| fcitx5 装好但切不了中文 | 没有 GTK/Qt 前端模块 | 装 `fcitx5-frontend-all`（不是 `fcitx5` 本体） |
| 图标主题缺图标 | dock 里回收站透明 | 换 Papirus；或给 dockitem 用绝对图标路径 |
| `onboard` 虚拟键盘段错误 | 启动即崩 | 改用 `xvkbd`；`matchbox-keyboard` 无边框关不掉，别装 |

---

## 11. 文件与资源清单

### 11.1 盒子上的关键文件

| 路径 | 内容 |
|---|---|
| `/boot/armbianEnv.txt` | `fdtfile=rockchip/rk3528-evb3-host.dtb`，`overlays=`（空） |
| `/boot/dtb/rockchip/rk3528-evb3-host.dtb` | **我们打的补丁 DTB（核心资产）** |
| `/boot/dtb/rockchip/rk3528-evb3-lp4x-v10.dtb` | 补丁前的基线 |
| `/boot/dtb/rockchip/rk3528-hk1-rbox-k8s.dtb` | 原厂 headless DTB（WiFi 接线参考） |
| `/usr/local/bin/tvbox-hdmi-watch.sh` | HDMI 分辨率看门狗 |
| `/usr/local/bin/tvbox-hdmi-boot.sh` | 开机重试 |
| `/root/evb3-host.dts` | 补丁 DTB 的源码（可直接改） |
| `/home/<user>/mate-panel-backup.dconf` | 面板配置备份 |
| `/boot/armbianEnv.txt.bak-usb` | DTB 切换前的备份 |

### 11.2 PC 侧素材

| 路径 | 内容 |
|---|---|
| `D:\DSH\dsh\刷机\Armbian_26.11.0_rockchip_hk1-rbox-k8s_noble_6.18.66_server_*.img.gz` | Armbian 镜像（1.12GB，sha256 `6d77b3b8...` 已验证） |
| `D:\DSH\dsh\刷机\1116-机顶盒DQ08 PRO／HK1 RBOX K8-...7z`（密码 ****） | **原厂 Android 固件包（2.4GB）** |
| `D:\DSH\dsh\_work\fw\img\RK3528_DC_DQ08_Pro_Multi_WIFI_13_20240419.2258.img` | 解出的 RKFW 格式完整镜像（2.36GB） |
| `D:\DSH\dsh\_work\fw\AP6275P_NVRAM.txt` | 提取的 AP6275P NVRAM（6764 字节） |
| `D:\DSH\dsh\_work\fw\1-先刷这个.7z` / `2-再刷我super分区.zip` | 原厂线刷包 / super 分区 |
| `D:\DSH\dsh\_tools\7zr.exe` | 独立 7z（用法 `7zr x -p**** -o<dir>`） |
| `D:\DSH\dsh\_work\tvbox\*.sh` | 本次所有诊断/操作脚本（~80 个，可直接复用） |

### 11.3 外部资源 URL

```
Armbian for K8S : https://github.com/ophub/amlogic-s9xxx-armbian/releases
厂商内核 6.1.174: https://github.com/ophub/kernel/releases/download/kernel_rk35xx/deb-6.1.174.tar.gz
钉钉 ARM64      : https://www.dingtalk.com/win/d/qd=linux_arm64
微信 ARM64      : https://dldir1v6.qq.com/weixin/Universal/Linux/WeChatLinux_arm64.deb
```

---

## 12. 当前版本的已知缺陷（接手前请知悉）

| 项 | 状态 | 影响 |
|---|---|---|
| WiFi 关联 | ✅ **5GHz 可用 / 2.4GHz 不可用** | 见 §8.1.1；需 DTB 开 SDIO + 开机 rebind |
| 蓝牙 | ❌ 内核无驱动 | 完全不可用 |
| HDMI 音频 | ❌ 无声 | 需 USB 声卡 |
| HDMI 冷启动 | ⚠️ 依赖物理 EDID | 偶尔需要拔插便携屏 |
| 便携屏兼容性 | ⚠️ 非标时序 | 必须锁 1080p，否则有条纹 |
| 顶部面板 | 已删除（用户要求） | 无系统托盘，靠 dock + 快捷键 |
| 第二个 USB 口 | ✅ 已修复 | 需 `rk3528-evb3-host.dtb` |

---

## 13. 如果只记三句话

1. **内核必须是 rk35xx 6.1.174，DTB 必须是 evb3 系（带 vop/hdmi 节点）**，这两条错了后面全是白工。
2. **显示问题的 90% 在便携屏的 EDID/供电，不在软件**；驱动的硬规则是"没 EDID 就不输出"，别试图绕过。
3. **WiFi 是"2.4GHz 频段不行"，不是全坏**（5GHz 已验证可用）；前提是 DTB 里 `mmc@ffc20000` 必须配上 `power-domains` + pinctrl，且开机要 rebind 一次 SDIO。
