# Hi3798MV100 主线内核（海纳思 / HiNas 盒子）

把海思 **Hi3798MV100**（Cortex-A7 ×4，32 位）机顶盒从厂商内核 `4.4.35_ecoo_*`
换成社区主线内核 **Linux 7.4.0-rc5** 的构建套件与板级支持。

本仓库**不是**内核 fork，只包含：

- 一块板子的设备树（`dts/`）
- 一个内核补丁（`patches/`）：`blkdevparts` 命令行分区解析 + DTS Makefile 挂接
- 一份已验证的内核配置（`config/`）
- 一键构建 / 刷写 / 回滚脚本（`scripts/`）
- 需要安装的模块清单（`modules/`）

SoC 支持本身来自社区项目 [histb-mainline](https://github.com/histb-mainline) 的
129 个补丁（时钟 CRG、FEMAC、dw-mshc、tsensor 等），本仓库在构建时自动拉取。

## 验证状态

在一台 Hi3798M V100 / 1 GB RAM / 8 GB eMMC 的海纳斯盒子上实测通过：

| 项目 | 结果 |
| --- | --- |
| 内核 | `7.4.0-rc5`（`/proc/version`） |
| eMMC | `mmcblk0` 7.28 GiB，p1–p9 分区全部识别 |
| 以太网 | `hisi-femac` 100 Mbps Full，内部 PHY，DHCP + IPv6 SLAAC 正常 |
| USB / RNG / I2C / DMA | 正常 |
| 温度 | `thermal_zone0` ~55 °C |
| tailscale | exit node 正常，`tun` 模块工作 |
| iptables NAT | `MASQUERADE` / `REDIRECT` / `TCPMSS` 正常 |
| 负载 | ~0.7（厂商 4.4 内核因 D 状态线程常年 6.7） |

## 为什么需要两个自定义件

### 1. eMMC 没有分区表 → `blkdevparts` 解析

这些盒子的 eMMC 前 1 MiB 是 uboot，`sfdisk` 报
`does not contain a recognized partition table`。p1–p9 完全由 bootloader
在命令行里描述：

```
blkdevparts=mmcblk0:1M(boot),1M(bootargs),4M(baseparam),4M(pqparam),4M(logo),20M(kernel),64M(busybox),512M(backup),-(ubuntu)
```

主线内核不认这个参数，所以补丁新增 `block/partitions/blkdevparts.c`，
在块设备探测时按 `磁盘名:大小(名字),…` 注册分区。启动日志会看到：

```
mmcblk0: p1(boot) p2(bootargs) p3(baseparam) p4(pqparam) p5(logo) p6(kernel) p7(busybox) p8(backup) p9(ubuntu)
```

### 2. 厂商设备树是通用的 → 板级 DTS

原厂只有 `model = "Hisilicon"`、`compatible = "hi3798mv100-series"`，
主线需要 `hisilicon,hi3798mv100` 才能匹配 machine。`dts/hi3798mv100-hinas.dts`
只启用网关需要的部分（串口 / eMMC / 以太网 / USB / DMA / RNG / I2C / GPIO），
显示、音频、编解码、GPU 全部保持 disabled。

板级文件里两个非默认值：

- `mac-address = [00 11 22 33 44 55]`：厂商 DTB 里就是这个 MAC，不固定的话
  DHCP 会换地址，机器直接失联（这盒子没接串口）
- `thermal-zones`：`hisi_thermal` 需要设备树里有 zone 引用 `&tsensor`，
  否则 probe 返回 `-ENODEV`，温度不可读

## 构建

依赖（Debian/Ubuntu 主机）：

```sh
sudo apt install build-essential bison flex libssl-dev libelf-dev bc \
     device-tree-compiler u-boot-tools quilt gcc-arm-linux-gnueabihf rsync
```

```sh
./scripts/build.sh
```

脚本会：下载 `v7.4-rc5` 源码 → 拉取 histb-mainline 补丁并全部应用 →
套用本仓库补丁和设备树 → 用 `config/config-7.4.0-rc5-hinas` 生成 `.config` →
编译 zImage/DTB 和所需模块 → 追加 DTB 并打包 `uImage`。

产物在 `build/out/`：

```
uImage                       # dd 到 /dev/mmcblk0p6
modules-7.4.0-rc5.tar.gz     # 解到 /lib/modules/7.4.0-rc5/
sha256sums.txt
```

镜像只有 9 MB 左右，p6 分区是 20 MiB，空间足够。

## 刷写与回滚

**先备份**（重要，这机器没有串口，刷坏了只能拆机 USB 刷机）：

```sh
ssh root@<box> 'dd if=/dev/mmcblk0p6 of=/root/p6-backup.bin bs=1M'
```

刷写：

```sh
scp build/out/uImage root@<box>:/root/
ssh root@<box> 'dd if=/root/uImage of=/dev/mmcblk0p6 bs=1M conv=fsync && sync && reboot'
```

回滚：

```sh
ssh root@<box> 'dd if=/root/p6-backup.bin of=/dev/mmcblk0p6 bs=1M conv=fsync && sync && reboot'
```

第一次启动后把模块装好：

```sh
tar xzf modules-7.4.0-rc5.tar.gz -C /lib/modules/7.4.0-rc5/
depmod -a 7.4.0-rc5
```

## 升级后必须处理的坑

1. **根分区只读**：这类系统的 `/etc/fstab` 里没有 `/` 条目，systemd 的
   `systemd-remount-fs` 会成功退出但不改挂载属性。补一行即可：

   ```
   UUID=<root-uuid>  /  ext4  defaults,noatime  0  1
   ```

2. **模块缺失**：direct-boot 配置把 DT 里声明的驱动都编译进内核，但
   `tun`、`zram`、netfilter 仍是模块。不装模块时 tailscale 和 NAT 都会失败。
   netfilter 是分层的，缺哪个补哪个（`xt_tcpudp` → `xt_REDIRECT` →
   `xt_MASQUERADE` → `ip6table_raw` …），见 `modules/modules.txt`。

3. **`uname` 被发行版改了**：海纳思把 `/bin/uname`、`/usr/bin/uname`
   换成硬编码 `4.4.35-generic` 的脚本，任何参数都返回旧版本号。
   判断真实内核请用 `/proc/version` 或 `/proc/sys/kernel/osrelease`。

4. **登录横幅**：`/etc/profile.d/99-helloworld.sh` 依赖厂商的
   `/proc/msp/pm_cpu`、`/sys/devices/soc0/soc_id` 和假 `uname`，
   升级后会显示 `hisilicon,hi3798mv100-`、空温度、`4.4.35-generic`。
   改读 `/proc/device-tree/model`、`arch`、`/proc/sys/kernel/osrelease`、
   `thermal_zone0` 即可。

## 看门狗（死机自动重启）

板子上的 SP805 需要设备树里启用 `wdt0` 才会注册 `/dev/watchdog0`：

```dts
&wdt0 {
	status = "okay";
	timeout-sec = <60>;
};
```

**不要**用 Debian 的 `watchdog` 包守护进程：它的默认配置里有 `ping = 1.1.1.1` 和
`interface = eth0`，而这台机器的默认路由走 VPN 隧道，隧道一断就会触发重启，
开机还是断的，形成重启循环。正确做法是让 systemd 自己喂狗：

```ini
# /etc/systemd/system.conf.d/watchdog.conf
[Manager]
RuntimeWatchdogSec=30
RebootWatchdogSec=2min
```

这样内核 panic 或硬 hang 时 PID1 停止喂狗，硬件 60 秒内复位，无需 `panic=`
参数。已验证：`echo c > /proc/sysrq-trigger` 触发 panic 后约 60–90 秒自动重启，
重启后 `RuntimeWatchdogUSec=30s` 自动恢复。

注意：写配置文件后要 `sync`——panic 测过一次因为只写进页缓存，掉电后文件变成
0 字节。

## 硬件/启动链说明

- 启动链：uboot（eMMC 前 1 MiB，p1）→ p6 里的 uImage → 内核挂载 p9
- 内核镜像格式：uImage（`0x27051956`），load/entry `0x02000000`，
  zImage 尾部追加 DTB（`CONFIG_ARM_APPENDED_DTB`）
- 命令行由 uboot 提供，包含 `mem=1G`（所以设备树里没有 memory 节点也能启动，
  本仓库的 DTS 还是补了一个）
- 该 SoC **只有 32 位**（Cortex-A7，无 AArch64）；mv200/mv300 才是 arm64

## 许可与致谢

- 内核补丁与设备树衍生自 Linux 内核，遵循 **GPL-2.0**（见 `COPYING`）；
  设备树同时沿用上游的 `GPL-2.0-or-later OR MIT`。
- SoC 支持来自 [histb-mainline](https://github.com/histb-mainline)：
  [patches](https://github.com/histb-mainline/patches)、
  [linux-config](https://github.com/histb-mainline/linux-config)；
  原作者 David Yang 等，详见各补丁的 `From:`/`Signed-off-by:`。
- 基线内核：[torvalds/linux v7.4-rc5](https://github.com/torvalds/linux/tree/v7.4-rc5)。
- 本仓库的 `blkdevparts.c`、板级 DTS、构建脚本由本仓库维护者编写。
