# RK3528 / HK1 RBOX K8 → Armbian 移植工程

把一台 RK3528 电视盒子（HK1 RBOX K8 / OEM DQ08 Pro）改造成可用的 Linux 桌面，并记录移植过程中所有验证过的硬件事实与踩坑，供后续移植 OpenHarmony 或其他系统参考。

> **核心原则**：TF 卡启动，eMMC 里的 Android 一个字节都不动，拔卡即回滚。

---

## 硬件

| 项 | 值 |
|---|---|
| SoC | Rockchip RK3528（4× Cortex-A53） |
| GPU | Mali-450（lima，GLES2 only） |
| RAM / 存储 | 4GB / eMMC 32GB（Android）+ TF 卡 64GB（Linux） |
| 无线 | Broadcom BCM4335 组合芯片（SDIO，WiFi + BT） |
| 有线 | stmmac 千兆 |
| 显示 | 1× HDMI（dw-hdmi / VOP2）+ 1× 模拟 TV（tve） |
| USB | ① EHCI/OHCI `ff100000`/`ff140000` ② dwc3 `fe500000`（OTG，默认未启用） |
| 调试串口 | UART `0xff9f0000`，115200，`console=ttyFIQ0` |

---

## 当前状态

| 功能 | 状态 | 说明 |
|---|---|---|
| 系统 | ✅ | Armbian noble 26.11 + 内核 `6.1.174-rk35xx-ophub` |
| 显示 | ✅ | 1080p@60，需用 evb3 系 DTB（带 vop/hdmi 节点） |
| 有线网络 | ✅ | 千兆，DHCP |
| **WiFi** | ✅ **5GHz** / ❌ 2.4GHz | 需 DTB 开 SDIO + 开机 rebind（见 §WiFi） |
| 蓝牙 | ❌ | 内核缺 SDIO HCI 传输层 |
| USB 第 2 口 | ✅ | 需 `dr_mode="host"` + VBUS regulator 常开 |
| 音频（3.5mm） | ✅ | 需把默认 sink 设为 acodec + DAC LINEOUT 拉满 |
| 音频（HDMI） | ❌ | RK3528 + 该内核的已知问题 |
| 中文输入法 | ✅ | fcitx5 + 拼音（需 `fcitx5-frontend-all`） |
| 办公/开发 | ✅ | LibreOffice、Geany、gcc/gdb、zathura |
| 微信 / 钉钉 | ✅ | 官方 ARM64 原生包 |

---

## 快速上手

### 1. 刷 Armbian 到 TF 卡

```bash
# 官方 ophub 镜像（按板型选）
Armbian_26.11.0_rockchip_hk1-rbox-k8s_noble_6.18.66_server_*.img.gz
# 用 balenaEtcher 或 dd 写入 TF 卡，插卡启动（自动优先于 eMMC）
```

### 2. 换内核（关键）

默认的 6.18 内核**没有 rk3528 的 VOP2/HDMI 匹配**，必须换 6.1.174：

```bash
curl -L -o deb-6.1.174.tar.gz \
  https://github.com/ophub/kernel/releases/download/kernel_rk35xx/deb-6.1.174.tar.gz
tar xzf deb-6.1.174.tar.gz -C ext
dpkg -i ext/deb-6.1.174/linux-image_6.1.174-1-rk35xx-ophub_arm64.deb \
        ext/deb-6.1.174/linux-dtb-rockchip64_6.1.174-1-rk35xx-ophub_arm64.deb
```

### 3. 用打补丁的 DTB

```bash
cp dts/rk3528-evb3-host.dts /root/
dtc -I dts -O dtb -o /boot/dtb/rockchip/rk3528-evb3-host.dtb /root/rk3528-evb3-host.dts
sed -i 's|^fdtfile=.*|fdtfile=rockchip/rk3528-evb3-host.dtb|' /boot/armbianEnv.txt
sed -i 's|^overlays=.*|overlays=|' /boot/armbianEnv.txt
```

这份 DTB 相对 `rk3528-evb3-lp4x-v10.dtb` 做了 4 处修改（详见 [docs/porting-notes.md](docs/porting-notes.md) §4.2）：

1. `tve@ff880000` → `status = "disabled"`（禁用模拟 TV 输出，它是"第二块屏幕/条纹"的来源）
2. `dwc3@fe500000` → `dr_mode = "host"`（启用第二个 USB 口）
3. `vcc5v0-otg-regulator` → `regulator-always-on`（该口 VBUS 常供电）
4. `mmc@ffc20000`（SDIO1）→ 启用 + `bus-width`/`cap-sdio-irq`/`pinctrl-0`/`power-domains`（WiFi 前提）

### 4. 安装辅助脚本

```bash
sudo install -m755 scripts/*.sh /usr/local/bin/
sudo install -m644 systemd/*.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now tvbox-hdmi-watch tvbox-hdmi-boot tvbox-wifi-init
```

---

## 目录结构

```
├─ docs/
│  ├─ porting-notes.md        移植交底（硬件事实、DTB、踩坑清单、OpenHarmony 建议）
│  └─ armbianEnv.txt.example  启动参数示例
├─ dts/
│  └─ rk3528-evb3-host.dts    打补丁的设备树源码（可直接编译）
├─ scripts/
│  ├─ tvbox-hdmi-watch.sh     分辨率看门狗（每 8 秒兜底 1080p）
│  ├─ tvbox-hdmi-boot.sh      开机多次重试设模式
│  ├─ tvbox-wifi-init.sh      开机 rebind SDIO 让 WiFi 枚举
│  ├─ tvbox-wifi              终端 WiFi 设置入口（nmtui）
│  └─ tvbox-vol               音量调节 + OSD
└─ systemd/                   对应的 service 单元
```

---

## 三个最容易踩的坑

1. **内核版本**：必须是 `6.1.174-rk35xx-ophub`。6.18 的 `rockchipdrm.ko` 里没有 `rk3528` 匹配串，装了也没有 `/dev/dri`。
2. **不要叠加多个 DTB overlay**：U-Boot 会整组应用失败并回退到基础 DTB，连累已生效的修改。所有改动直接编进 DTB 文件。
3. **WiFi 是 5GHz 可用、2.4GHz 不可用**：不是驱动坏了，别在 2.4G 上反复排查；前提是 DTB 里 SDIO 控制器必须配 `power-domains`，且开机要 rebind 一次。

完整清单见 [docs/porting-notes.md](docs/porting-notes.md) §10「踩坑清单」。

---

## 已知未解决问题

- **2.4GHz WiFi**：`ASSOC_REJECT status 16`（本地固件拒绝），怀疑 NVRAM 的 2.4G 信道表不匹配
- **蓝牙**：内核无 SDIO HCI 传输层，`hciconfig hci0 up` 报 I/O error
- **HDMI 音频**：驱动层无输出
- **HDMI 冷启动**：依赖显示器 EDID，某些便携屏需要物理拔插

---

## 许可

MIT。硬件寄存器/固件相关内容版权归各自厂商所有，本仓库只包含脚本、设备树改动与文档。
