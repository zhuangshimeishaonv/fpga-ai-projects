# DE1-SoC 精简裸机游戏机系统

## 定位

这是一个不运行 Linux、U-Boot runtime、rootfs 或设备树的 DE1-SoC
游戏机系统。Cyclone V HPS 的 Cortex-A9 负责游戏逻辑和生成渲染命令，
PL GPU 负责三角形光栅化、Z-buffer、DDR 帧缓冲写入和 640×480 VGA
扫描输出。

当前版本是经过实板验证的开发版。上电后的 DDR 初始化、SOF 下载和
首个程序装载仍通过 JTAG 完成；游戏镜像随后通过板卡千兆网口送入 DDR。
它不是 Linux 系统，也不加载内核或设备树。TF 卡自主启动属于下一发布
阶段，不能把“JTAG 可运行”误写成“已经可以脱离电脑上电启动”。

## 当前游戏

1. `DOOM FREEDOOM`：完整 FreeDoom WAD，由裸机 Doom 移植运行。
2. `NEON SNAKE`：驻留菜单程序内的轻量游戏。
3. `BRICK BLASTER`：驻留菜单程序内的轻量游戏。

菜单使用 `KEY2`、`KEY3` 切换，`KEY0` 启动。

- 内置游戏中，同时按住 `KEY2 + KEY3` 约 45 帧返回菜单。
- Doom 中，同时按住四个 KEY 约 90 个游戏 tick 返回菜单。

## 软件和内存布局

| 地址 | 内容 |
|---|---|
| `0x01000000` | 裸机 Doom 程序 |
| `0x03000000` | UDP 网络加载器 |
| `0x06000000` | 常驻游戏机菜单 |
| `0x06800000` | VoxelCraft 裸机游戏 |
| `0x06f00000` | 菜单栈顶 |
| `0x10000000` | FreeDoom WAD |
| `0x20000000` | RGB565 framebuffer 0 |
| `0x20100000` | RGB565 framebuffer 1 |

菜单使用邮箱标识 `GCS1`（`0x47435331`），对外提供帧计数、当前选择、
GPU 帧计数和故障码，便于 JTAG 在没有串口的情况下验证运行状态。

## 构建

在 Windows PowerShell 中调用 WSL：

```powershell
bash -lc "/mnt/e/FPGA_Projects/de1soc_game_console/scripts/build_game_console.sh"
bash -lc "/mnt/e/FPGA_Projects/de1soc_game_console/scripts/build_net_loader.sh"
bash -lc "/mnt/e/FPGA_Projects/de1soc_game_console/scripts/build_doom_baremetal.sh"
```

生成物：

- `software/game_console/build/game_console.bin`
- `software/stage1/build/stage1.bin`（部署名 `voxelcraft.bin`）
- `software/net_loader/build/net_loader.bin`
- `software/doom_baremetal/build/doom_baremetal.bin`
- `software/game_console/build/menu.ppm`

菜单构建会同时编译 host preview，并输出与目标机相同绘制逻辑生成的
640×480 PPM，作为软件回归门。

## 远程主机启动

先把以下文件放到 `C:\Users\viva\de1soc_gpu_gate`：

- `game_console.bin`
- `doom_console.bin`
- `net_loader.bin`
- `freedoom1.wad`
- `udp_loader_send.py`
- `jtag_start_net_loader.cfg`
- `start_game_console_remote.ps1`

在已经完成 SOF 下载和 DDR Stage0 校准的前提下运行：

```powershell
powershell -ExecutionPolicy Bypass -File `
  C:\Users\viva\de1soc_gpu_gate\start_game_console_remote.ps1
```

同一次上电期间 WAD 已经在 `0x10000000` 时，可加 `-SkipWad`，把启动
时间从约一分钟缩短为数秒。断电或 HPS DDR 复位后不能使用该选项。

## 验证记录（2026-07-27）

- UDP Doom：474,868 bytes，传输 CRC32 `0x6c408429`
- UDP 菜单：7,760 bytes，传输 CRC32 `0x05b629c5`
- CPU PC 位于菜单地址区，MMU、I-cache、D-cache 均开启
- 菜单帧：`683 -> 802`
- GPU 帧：`174816 -> 174941`
- 选择项：`0`
- 故障码：`0x00000000`
- 结论：`GAME_CONSOLE_RUNTIME_PASS`

## 已知边界与下一阶段

当前可靠闭环是“安全停机/下载 SOF → DDR Stage0 → JTAG 启动网络加载器
→ UDP 装入游戏 → 菜单”。下一阶段应制作一个 BootROM 可接受的最小
TF 启动链：只做时钟、DDR、桥和网口初始化，随后从 TF 原始分区或 FAT
加载菜单与游戏；不引入 Linux、设备树或通用发行版用户空间。

在完成真实 TF 冷启动测试前，任何 SFP/SPL 文件都只能标记为候选件。
