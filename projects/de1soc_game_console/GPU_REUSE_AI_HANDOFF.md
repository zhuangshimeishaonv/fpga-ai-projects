# DE1-SoC VGX GPU 工程复用与 AI 交接说明

> 更新日期：2026-07-29  
> 工程根目录：`E:\FPGA_Projects\de1soc_game_console`  
> 目标板：Terasic DE1-SoC  
> FPGA：Cyclone V `5CSEMA5F31C6`  
> 当前工具：Quartus Prime 25.1std.0 Build 1129 Lite Edition  
> 当前运行方式：JTAG 初始化硬件和 HPS，板载千兆网口向 DDR 加载裸机程序  
> 当前不使用 Linux，也不依赖 TF 卡自主启动

---

## 1. 给接手 AI 的最短说明

这是一个已经在 DE1-SoC 实板运行的固定功能、命令驱动型 FPGA GPU。
Cortex-A9 负责游戏逻辑和生成渲染命令；PL 端 GPU 通过 128-bit
F2SDRAM 读取 HPS DDR 中的命令环，执行几何变换、三角形光栅化、Z 测试、
纹理采样、固定功能像素着色、Alpha/Fog，并把片上 Tile 写入 DDR
Framebuffer，最后以 640×480 RGB565 通过 VGA 输出。

接手后不要从旧 Linux、旧 DoomGPU、旧 TF 镜像或旧
`AI_HANDOFF_MANUAL.md` 复制设计。当前唯一有效工程是：

```text
E:\FPGA_Projects\de1soc_game_console
```

如果只是增加游戏或编写新的 ARM 裸机渲染程序，通常不需要修改 RTL 或重新
综合。优先复制 `software/stage1` 的启动、MMU、命令环和双缓冲框架，通过
现有 GPU ABI 提交命令。

当前最终实板回归结果：

```text
ALL_GAMES_REGRESSION_PASS games=10 menu=pass play=pass exit=pass gpu_faults=0
```

对应检查点：

```text
checkpoints\20260730_gpu_reuse_handoff_v1
```

该检查点在 2026-07-29 完整实板回归基线上增加了本交接文档、保存记录、
完整源码依赖、Quartus 报告和归档校验清单；没有修改已经验证的 RTL、SOF
或裸机程序。详细保存范围见：

```text
docs\PROJECT_SAVE_RECORD_20260730.md
```

---

## 2. 当前权威文件

### 2.1 Quartus 和 Platform Designer

```text
hardware\gpu_quartus\gpu_bridge_gate.qpf
hardware\gpu_quartus\gpu_bridge_gate.qsf
hardware\gpu_quartus\gpu_bridge_top.v
hardware\gpu_quartus\vga_output.sdc
hardware\gpu_system\gpu_system.qsys
hardware\ip\voxel_gpu_shell\voxel_gpu_shell_hw.tcl
```

当前 SOF：

```text
hardware\gpu_quartus\output_files\gpu_bridge_gate.sof
SHA-256:
489d407848c0d8b134efda626548af8f0687175fec40ca3885d99d3a702f1dfe
```

### 2.2 GPU RTL

```text
hardware\rtl\voxel_gpu_shell.sv
hardware\rtl\voxel_command_processor.sv
hardware\rtl\voxel_geometry_frontend.sv
hardware\rtl\voxel_raster_core.sv
hardware\rtl\voxel_pixel_shader.sv
hardware\rtl\voxel_texture_rom.sv
hardware\rtl\voxel_texture_atlas.hex
hardware\rtl\voxel_tile_flusher.sv
hardware\rtl\voxel_ddr_arbiter.sv
hardware\rtl\voxel_vga_scanout.sv
hardware\rtl\voxel_input_controller.sv
```

### 2.3 ARM 侧参考实现

```text
software\stage1\stage1.c
software\stage1\start.S
software\stage1\stage1.ld
software\common\doom_gpu_v2.h
software\common\usb_hid.c
software\common\usb_hid.h
```

其中：

- `stage1.c` 是最完整的 GPU 使用示例，包含纹理三角形、Tile 分箱、
  双 Framebuffer、命令环、MMU 和非缓存映射。
- `doom_gpu_v2.h` 只是较小的 RECT/COLUMN/SPAN 辅助层，不包含全部高级命令。
- `game_console.c` 大部分内置游戏直接用 CPU 写 RGB565 Framebuffer，
  适合参考系统切换、USB 输入和双缓冲，但不是高级 3D GPU API 的完整示例。
- `doomgeneric_baremetal.c` 是独立大型裸机程序跳转、缓存维护和返回菜单的参考。

### 2.4 当前软件产物

```text
software\game_console\build\game_console.bin
SHA-256 151e23ff9df452bf0363ab1ab89667d1756ef9c70663f14bf6205e3161676cef

software\stage1\build\stage1.bin
SHA-256 948513bc5ec96e499bfccb181996fa1e2bc3665d7f5acd96ee7d486ff84c7c82

software\doom_baremetal\build\doom_baremetal.bin
SHA-256 b2489b1edbe679e41185cebe7b6037082dc23406c1c04bd558d5cf886e9788d8
```

---

## 3. 系统架构

```text
                         HPS / Cortex-A9
  +---------------------------------------------------------+
  | 游戏逻辑、相机、世界、碰撞、AI                          |
  | 固定点矩阵/顶点数据或 GPU 3D 命令                       |
  | USB DWC2 Host：键盘和鼠标                               |
  |                                                         |
  | DDR：                                                   |
  |   0x02000000  GPU command ring                          |
  |   0x20000000  framebuffer 0                             |
  |   0x20100000  framebuffer 1                             |
  +----------------------+----------------------------------+
                         |
          LWH2F CSR      |       F2SDRAM 128-bit
          0xFF200000     |
                         v
  +-------------------------- FPGA / PL ---------------------+
  | Command Processor                                      |
  |        |                                                |
  | Geometry Frontend：矩阵、投影、3D triangle              |
  |        |                                                |
  | Four-lane Raster Core + Z16                             |
  |        |                                                |
  | Perspective Texture Sampler                            |
  |        |                                                |
  | Fixed-function Pixel Shader：light/alpha/fog            |
  |        |                                                |
  | 320×240 RGB565/Z16 Tile                                |
  |        |                                                |
  | Tile Flusher -> HPS DDR framebuffer                     |
  |        |                                                |
  | DDR VGA Scanout -> 640×480 ADV7123 VGA                  |
  +---------------------------------------------------------+
```

当前 Platform Designer 中 GPU Tile 参数的真实值是：

```text
RASTER_WIDTH  = 320
RASTER_HEIGHT = 240
```

640×480 画面由 `stage1.c` 按 2×2 Tile 提交。不要采用旧文档中曾出现的
160×96 或“内部320×240直接2倍放大”的描述；应以当前
`gpu_system.qsys`、`create_gpu_system.tcl` 和 RTL 为准。

---

## 4. GPU Platform Designer 组件接口

组件定义：

```text
hardware\ip\voxel_gpu_shell\voxel_gpu_shell_hw.tcl
```

### 4.1 接口

| 接口 | 类型 | 方向 | 作用 |
|---|---|---|---|
| `clock` | clock | sink | GPU 主时钟，当前为 HPS `h2f_user0_clock` 100 MHz |
| `reset` | reset | sink | 与 GPU 时钟关联的同步释放复位 |
| `csr` | Avalon-MM | slave | 32-bit 控制/状态寄存器 |
| `ddr_master` | Avalon-MM | master | 128-bit 命令读取和 Framebuffer 写入 |
| `vga` | conduit | source | RGB、HS、VS、Blank、Sync、Pixel Clock |
| `input` | conduit | sink | `KEY[3:0]`，低有效输入 |

### 4.2 当前连接

在 `gpu_system.qsys` 中：

```text
hps.h2f_lw_axi_master -> gpu.csr
gpu.ddr_master        -> hps.f2h_sdram0_data
hps.h2f_user0_clock   -> gpu.clock
hps.h2f_user0_clock   -> hps.f2h_sdram0_clock
```

GPU CSR 在轻量 HPS-to-FPGA 窗口中的偏移为 `0x0000`，所以 Cortex-A9
物理地址为：

```text
0xFF200000
```

### 4.3 把 GPU 加到另一个 Platform Designer 工程

1. 将 `hardware/ip/**/*` 加入递归 IP Search Path。
2. 实例化 `voxel_gpu_shell`。
3. 把 `clock/reset` 接到同一可靠时钟域。
4. 把 `csr` 接到 HPS LWH2F 或其他可访问的 Avalon-MM 主设备。
5. 把 `ddr_master` 接到至少 128-bit、支持 burst 的 DDR Avalon-MM 接口。
6. 导出 `vga` 和 `input` conduit。
7. 为 DDR master 配置完整目标地址范围；当前 GPU 发出的是 HPS 物理地址。
8. 重新生成 Platform Designer HDL，并检查生成的 QIP 确实引用当前 RTL。
9. 重新做仿真、完整 Quartus 编译和 STA，不能直接复用旧 SOF。

对于同一块 DE1-SoC，最安全的复用方式是复制整个
`hardware/gpu_system` 和 `hardware/gpu_quartus`，然后只修改需要的模块；
不要重新手工猜测 HPS DDR 参数和板级引脚。

---

## 5. 时钟、复位与非一致性

### 5.1 时钟

- GPU、CSR、命令处理、几何、光栅和 F2SDRAM：100 MHz
  `h2f_user0_clock`。
- VGA 输出：从 100 MHz 域产生约 25 MHz 像素节拍。
- 当前时序约束：`hardware/gpu_quartus/vga_output.sdc`。

### 5.2 非缓存一致性

Cyclone V 的 FPGA-to-SDRAM 访问不与 Cortex-A9 L1/L2 Cache 硬件一致。
这是复用时最容易产生“命令写了但 GPU 看不到”或“屏幕偶尔旧帧”的原因。

当前 `stage1.c` 的做法：

- 普通 ARM 代码和数据使用缓存。
- `0x02000000..0x023FFFFF` GPU 命令环映射为 Normal Non-cacheable。
- GPU 共享诊断区同样使用非缓存映射。
- CSR 映射为 Device。
- 发布 `RING_TAIL` 前执行数据同步屏障。

如果新程序把命令环或 Framebuffer 映射成 Cacheable，必须显式清理
Cortex-A9 L1 和 PL310 L2；否则不要声称命令或画面已提交成功。

---

## 6. 固定内存布局

| 物理地址 | 当前用途 |
|---:|---|
| `0x01000000` | Doom 裸机程序 |
| `0x02000000` | GPU 命令环，当前大小 4 MiB |
| `0x02400000` | Stage1 profile/诊断区 |
| `0x03000000` | UDP 网络加载器 |
| `0x03FEB000` | JTAG 输入注入与跨程序诊断 |
| `0x03FE8000` | USB HID 诊断块 |
| `0x06000000` | 驻留游戏机菜单 |
| `0x06800000` | VoxelCraft/Stage1 |
| `0x10000000` | FreeDoom WAD |
| `0x20000000` | 640×480 RGB565 Framebuffer 0 |
| `0x20100000` | 640×480 RGB565 Framebuffer 1 |
| `0xFF200000` | GPU LWH2F CSR |
| `0xFFD08094` | 跨程序 mailbox |

新程序可以换自己的代码地址，但不要与命令环、Framebuffer、驻留菜单、
WAD 或诊断窗口重叠。

---

## 7. GPU 身份与能力

当前 RTL 中：

```text
HW_ID       = 0x56475833  // "VGX3"
ABI_VERSION = 0x00030000
CAPS        = 0x00000FFF
```

虽然硬件内部已经加入后续 VGX5 几何能力，为了兼容已有软件，HW_ID 仍保留
`VGX3`。新软件必须同时检查 `HW_ID`、ABI major 和 `CAPS`，不能仅凭名字
推断功能。

该 GPU 是固定功能 GPU，不是 OpenGL/Vulkan GPU，也没有可下载的通用
shader ISA。所谓 Shader 是可由状态命令配置的固定功能像素流水线。

---

## 8. CSR 寄存器

基地址 `0xFF200000`，32-bit little-endian。下表偏移来自当前 RTL：

| 偏移 | 名称 | 作用 |
|---:|---|---|
| `0x000` | `HW_ID` | `0x56475833` |
| `0x004` | `ABI_VERSION` | `0x00030000` |
| `0x008` | `CAPS` | 能力位 |
| `0x00C` | `STATUS` | ready/busy/flush/scanout |
| `0x010` | `CONTROL` | fault reset、scanout控制 |
| `0x014` | `FAULT_CODE` | 锁存错误码 |
| `0x018` | `FAULT_ADDRESS` | 出错命令/地址 |
| `0x020` | `RING_BASE` | 命令环物理地址 |
| `0x024` | `RING_SIZE` | 2的幂，单位字节 |
| `0x028` | `RING_HEAD` | FPGA消费位置 |
| `0x02C` | `RING_TAIL` | ARM生产位置 |
| `0x030` | `DOORBELL` | 唤醒命令读取 |
| `0x040` | `FRONT_BUFFER` | 当前显示地址 |
| `0x044` | `BACK_BUFFER` | 后台地址 |
| `0x048` | `DEPTH_BUFFER` | 深度相关配置 |
| `0x04C` | `FRAME_COUNTER` | 已显示帧数 |
| `0x0C0` | `DEBUG_ADDRESS` | Tile像素诊断地址 |
| `0x0C4` | `DEBUG_COLOR` | RGB565读回 |
| `0x0C8` | `DEBUG_DEPTH` | Z16读回 |
| `0x0CC` | `RASTER_PIXELS` | 最近图元写像素数 |
| `0x0D0` | `INPUT_STATE` | 板载KEY状态 |
| `0x0E0` | `SCAN_UNDERRUN` | VGA DDR供数不足次数 |
| `0x0E4` | `FLUSH_BEATS` | Tile写DDR beat数 |
| `0x0E8` | `TILE_GEOMETRY` | 当前Tile高宽 |

寄存器的最终权威实现位于：

```text
hardware\rtl\voxel_gpu_shell.sv
```

---

## 9. 命令环协议

### 9.1 初始化

参考 `software/stage1/stage1.c`：

1. 验证 `HW_ID/ABI_VERSION/CAPS`。
2. 清除旧 fault。
3. 等待 GPU 空闲。
4. 设置 `RING_BASE = 0x02000000`。
5. 设置 `RING_SIZE = 0x00400000`。
6. 从当前 `RING_HEAD` 初始化本地 tail。
7. 写完整命令后执行 `dsb`。
8. 发布 `RING_TAIL`。
9. 写 `DOORBELL`。

命令不能覆盖尚未消费的数据。每条命令必须按16字节对齐，长度为1到4个
16-byte beat。

### 9.2 命令头

```text
word0[7:0]   = opcode
word0[31:16] = 命令长度，单位为16-byte beat
```

### 9.3 当前指令

| Opcode | 指令 | 长度 |
|---:|---|---:|
| `0x03` | `CLEAR` | 16 B |
| `0x20` | `TRIANGLE` | 32 B |
| `0x21` | `RECT` | 16 B |
| `0x22` | `COLUMN` | 16 B |
| `0x23` | `SPAN` | 16 B |
| `0x24` | `CIRCLE` | 16 B |
| `0x30` | `FLUSH_TILE` | 16 B |
| `0x40` | `SET_SHADER` | 16 B |
| `0x41` | `TEX_TRI` | 64 B |
| `0x42` | `SET_MATRIX` | 64 B |
| `0x43` | `DRAW_TRI_3D` | 32 B |

完整位域必须查看：

```text
docs\GPU_ABI.md
software\stage1\stage1.c
hardware\rtl\voxel_raster_core.sv
hardware\rtl\voxel_geometry_frontend.sv
```

不要根据旧版本或指令名字猜测位域。

### 9.4 最小帧提交顺序

对于当前 320×240 Tile：

```text
for tile_y in 0..1:
    for tile_x in 0..1:
        CLEAR
        SET_SHADER（需要纹理时）
        TRIANGLE / TEX_TRI / DRAW_TRI_3D ...
        FLUSH_TILE 到后台 Framebuffer 对应偏移

等待 ring head == tail 且 flush 完成
等待安全的显示切换时机
写 FRONT_BUFFER
交换前后台 Framebuffer
```

`stage1.c:submit_tiles()` 是当前正确参考，不要只提交中心 Tile，否则会出现
屏幕只有一部分有画面、其余区域保持旧色或背景色。

---

## 10. 新程序复用 GPU 的推荐方法

### 10.1 推荐：复制 Stage1 骨架

复制：

```text
software\stage1\start.S
software\stage1\stage1.ld
software\stage1\stage1.c
scripts\build_stage1.sh
```

然后保留以下部分：

- 启动向量和栈；
- MMU identity map；
- 命令环非缓存映射；
- GPU身份检查；
- ring head/tail 管理；
- `emit_clear()`、`emit_flush()`；
- `emit_ring_tri()`；
- `emit_shader_state()`；
- `emit_ring_tex_tri()`；
- `submit_tiles()`；
- 双 Framebuffer 和安全切换；
- fault、underrun、frame counter检查。

替换世界生成、场景、相机和输入逻辑即可。

### 10.2 只画2D

可直接使用：

```text
software\common\doom_gpu_v2.h
```

它提供 RECT、COLUMN、SPAN 的最小命令写入函数。调用者仍负责：

- ring空间检查；
- cache/内存属性；
- 屏障；
- 发布 tail；
- Tile flush；
- Framebuffer切换。

### 10.3 做新的3D游戏

优先使用两种路径之一：

1. CPU完成世界裁剪和投影，提交 `TEX_TRI`；
2. CPU提交矩阵和对象空间三角形，使用 `SET_MATRIX + DRAW_TRI_3D`。

复用时先在一个简单三角形/立方体上证明：

- winding正确；
-近平面行为正确；
-深度方向正确；
-纹理坐标和透视除法正确；
-四个Tile都被flush；
-frame counter增长且fault为0。

之后再加入复杂世界，不要直接从完整游戏画面反推硬件问题。

---

## 11. 构建

### 11.1 工具路径

当前本机构建工具：

```text
Quartus:
E:\intelFPGA_lite\25.1\quartus

Icarus Verilog:
E:\Tools\iverilog\bin

ARM GNU bare-metal工具链:
WSL PATH 中的 arm-none-eabi-gcc
```

### 11.2 ARM软件

PowerShell中执行：

```powershell
wsl -e bash -lc "cd /mnt/e/FPGA_Projects/de1soc_game_console && ./scripts/build_stage1.sh"
wsl -e bash -lc "cd /mnt/e/FPGA_Projects/de1soc_game_console && ./scripts/build_game_console.sh"
wsl -e bash -lc "cd /mnt/e/FPGA_Projects/de1soc_game_console && ./scripts/build_doom_baremetal.sh"
wsl -e bash -lc "cd /mnt/e/FPGA_Projects/de1soc_game_console && ./scripts/build_net_loader.sh"
```

### 11.3 重新生成 Platform Designer

```powershell
powershell -ExecutionPolicy Bypass -File `
  E:\FPGA_Projects\de1soc_game_console\scripts\regen_gpu_system.ps1
```

该脚本有两个重要门禁：

- 必须使用递归自定义 IP Search Path；
- 生成后的 SystemVerilog 必须与 `hardware\rtl` 源文件哈希一致。

省略递归 Search Path 会生成一个没有 GPU 的 HPS-only 系统；把输出目录写成
`generated\synthesis` 会形成错误的双层 `synthesis\synthesis` 并使 Quartus
继续编译旧 HDL。

### 11.4 Quartus完整编译

```powershell
Push-Location E:\FPGA_Projects\de1soc_game_console\hardware\gpu_quartus
& E:\intelFPGA_lite\25.1\quartus\bin64\quartus_sh.exe `
  --flow compile gpu_bridge_gate
Pop-Location
```

预期产物：

```text
hardware\gpu_quartus\output_files\gpu_bridge_gate.sof
hardware\gpu_quartus\output_files\gpu_bridge_gate.fit.rpt
hardware\gpu_quartus\output_files\gpu_bridge_gate.sta.rpt
hardware\gpu_quartus\output_files\gpu_bridge_gate.flow.rpt
```

---

## 12. 仿真

当前自检入口：

```powershell
scripts\run_command_sim.ps1
scripts\run_geometry_sim.ps1
scripts\run_raster_sim.ps1
scripts\run_vga_sim.ps1
scripts\run_input_sim.ps1
scripts\run_shell_sim.ps1
```

测试平台位于：

```text
hardware\sim\tb_voxel_command_processor.sv
hardware\sim\tb_voxel_geometry_frontend.sv
hardware\sim\tb_voxel_raster_core.sv
hardware\sim\tb_voxel_vga_scanout.sv
hardware\sim\tb_voxel_input_controller.sv
hardware\sim\tb_voxel_gpu_shell.sv
```

任何 RTL 改动至少执行受影响单元仿真和 `run_shell_sim.ps1`。光栅、纹理、
矩阵、DDR burst或VGA改动不能只靠重新下载SOF观察屏幕。

软件画面可用以下工具离线验证：

```text
tools\rasterize_commands.py
tools\rgb565_dump_to_png.py
scripts\preview_game_frames.sh
```

---

## 13. 当前资源与时序基线

来自当前 `gpu_bridge_gate.fit.summary`：

| 资源 | 使用量 |
|---|---:|
| ALM | `9,085 / 32,070`，28% |
| Registers | 12,619 |
| Block memory bits | `2,671,840 / 4,065,280`，66% |
| RAM Blocks | `352 / 397`，89% |
| DSP Blocks | `59 / 87`，68% |
| PLL | 0 / 6 |
| DLL | 1 / 4 |

当前 RAM Block 已经达到89%，这是比ALM更紧的资源。不要因为ALM只用了28%
就无约束增加Tile RAM、纹理ROM或多份Z-buffer。

当前 `gpu_bridge_gate.sta.summary`：

- Slow 1100mV 85C、100 MHz GPU setup slack：`+1.025 ns`
- Slow 1100mV 0C、100 MHz GPU setup slack：`+0.914 ns`
- 所列 setup/hold/recovery/removal/min-pulse TNS 均为0

修改硬件后必须检查标准工艺角下完整的setup/hold路径集合，而不是只看一条
worst path；也不能只看资源利用率或“Fitter Successful”。

---

## 14. 上板和部署

远程Windows线缆主机：

```text
192.168.1.143
Quartus: C:\FPGA\intelFPGA_lite\25.1\quartus
当前部署目录:
C:\Users\viva\de1soc_vgx5_geometry_games_v2
```

### 14.1 重新下载SOF

不要在 Cortex-A9 正通过 HPS-FPGA bridge 访问 PL 时直接重配 SOF，否则可能
把CPU卡在未完成的总线事务中。

使用两阶段安全脚本：

```text
scripts\remote_run_gpu_gate.ps1
scripts\halt_and_verify_hps.ps1
scripts\program_sof_and_run_stage0.ps1
```

流程：

```text
halt CPU0并生成一次性证据
-> 校验SOF和Stage0 SHA-256
-> 检查HPS/FPGA JTAG ID
-> 下载SOF
-> 运行DDR/GPU Stage0门禁
```

### 14.2 启动当前游戏系统

在SOF和DDR初始化已经完成后：

```powershell
& 'C:\Users\viva\de1soc_vgx5_geometry_games_v2\start_game_console_remote.ps1' `
  -DeployDir 'C:\Users\viva\de1soc_vgx5_geometry_games_v2' `
  -SkipWad
```

`-SkipWad` 现在会先在安全网络加载器状态验证 DDR 中的 WAD；验证失败会
自动改为完整重传。不要恢复成无条件跳过。

当前加载地址：

```text
Doom        -> 0x01000000
VoxelCraft  -> 0x06800000
Menu        -> 0x06000000
FreeDoom WAD-> 0x10000000
```

---

## 15. 验证门禁

### 15.1 GPU库与运行状态

```text
scripts\jtag_verify_game_library.cfg
scripts\jtag_probe_game_console.cfg
scripts\jtag_probe_voxelcraft.cfg
scripts\jtag_profile_doom_software.cfg
scripts\jtag_gpu_color_quad_test.cfg
```

### 15.2 全游戏回归

```text
scripts\jtag_test_all_games.cfg
```

该脚本验证：

- 菜单；
- Dashboard；
- Settings和三个开关；
- 10个游戏逐个进入；
- 每个游戏实际执行专属操作；
- UI/runtime frame增长；
- GPU frame增长；
- GPU fault始终为0；
- ESC返回菜单。

### 15.3 USB

```text
scripts\jtag_probe_usb_hid.cfg
scripts\jtag_dump_hid_raw.cfg
```

无线接收器的键盘和鼠标可能属于不同interrupt endpoint。必须按端点观察
packet、last result、DATA toggle和recovery，不能用全局READY或鼠标仍有
报告来证明键盘端点健康。

### 15.4 通过条件

至少满足：

```text
HW_ID/ABI/CAPS匹配
ring head最终追上tail
FAULT_CODE == 0
SCAN_UNDERRUN不增长
FRAME_COUNTER持续增长
Framebuffer地址合法且切换
CPU PC位于预期程序地址范围
```

---

## 16. 已知陷阱

1. `AI_HANDOFF_MANUAL.md` 是旧工程历史，编码已损坏，不是当前权威说明。
2. `docs/GPU_ABI.md` 中个别Tile尺寸文字可能落后；尺寸必须读当前Qsys/RTL。
3. `hardware/quartus` 是早期DDR bring-up；当前GPU工程是
   `hardware/gpu_quartus`。
4. `software/tf_boot`、`tf_flasher`、`release/*.img` 是TF启动实验，不是当前
   运行路径。
5. 不要无条件使用 `-SkipWad`。
6. 不要在CPU访问bridge时直接重新下载SOF。
7. 不要把F2SDRAM当成cache-coherent。
8. 不要只修改 `hardware/rtl` 后跳过Platform Designer重新生成；Quartus可能
   继续编译generated目录里的旧拷贝。
9. 不要只提交一个Tile；当前640×480需要2×2个320×240 Tile。
10. 不要把固定功能Shader描述成通用可编程Shader。
11. 不要只看单条关键路径；检查标准工艺角的完整setup/hold集合和TNS。
12. 当前RAM Blocks为89%，硬件扩展优先考虑复用存储、减少复制和增加ALM/DSP
    计算，而不是继续大量堆BRAM。

---

## 17. 建议的接手顺序

1. 阅读本文件。
2. 阅读 `docs/GPU_ABI.md`，并用当前RTL核对所有会使用的位域。
3. 运行六组RTL仿真。
4. 运行ARM软件主机自检和构建。
5. 对现有SOF执行只读JTAG身份、GPU fault和frame检查。
6. 运行 `jtag_test_all_games.cfg`，建立未修改基线。
7. 如果只开发新游戏，复制Stage1骨架，不改RTL。
8. 如果必须改RTL，先增加能复现目标/故障的自检testbench。
9. 重新生成Qsys，确认source-identity gate通过。
10. 完整Quartus compile，检查Fitter资源和完整STA。
11. 使用halt gate安全下载SOF。
12. 先跑简单图元，再跑新游戏，最后运行完整回归。

---

## 18. 当前交付结论

该工程的GPU已经具备可复用的：

- DDR命令环；
- 2D图元；
- 三角形光栅化；
- Z-buffer；
- 透视正确纹理插值和采样；
- 固定功能光照、Alpha和Fog；
- 硬件矩阵/透视几何前端；
- Tile到DDR写回；
- 640×480 RGB565双缓冲VGA输出；
- HPS裸机参考驱动；
- 模块级仿真；
- JTAG诊断；
- 10游戏端到端实板回归。

对下一个AI而言，最有价值的复用途径不是重新设计GPU，而是保留当前硬件，
从 `software/stage1/stage1.c` 提取一个干净的 `vgx_runtime` 软件层，再让
不同游戏只提交场景、材质和绘制命令。只有在现有指令确实不能表达目标效果，
并且仿真能够证明新增功能正确时，才扩展RTL和ABI。
