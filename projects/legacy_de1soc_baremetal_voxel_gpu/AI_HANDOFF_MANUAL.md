# DE1-SoC 裸机体素 GPU 工程——AI 交接说明书

> **2026-07-26 最新实现说明（优先于本文后续历史描述）**
>
> 工程已经从旧的“320×240 framebuffer 直接 2×放大”演进为：
> `640×480 场景三角形 → 四个 320×240 片上光栅 tile → FLUSH 到 HPS DDR
> 双缓冲 → DDR scanout → 原生 640×480 VGA`。颜色 tile 和 Z tile 仍在片上，
> 完整的两个 RGB565 framebuffer 位于 `0x20000000`、`0x20100000`。scanout
> 在垂直消隐时锁存 FRONT_BUFFER；Stage1 会等待该锁存后才复用旧前台缓冲，
> 第一个完整帧生成前保持 scanout 关闭。
>
> Stage1 已经读取输入 CSR 并实现可玩的裸机 Minecraft Classic 风格循环：
> W/A/S/D 移动、方向键视角、Space 跳跃、Shift 潜行、E 破坏、Q 放置，
> 以及碰撞、重力、raycast、9 格 hotbar、生命值 HUD。当前世界为
> 32×16×32，含程序化地形、水、树和建筑；近景材质使用最多 8×8 子块细分，
> 另有方向明暗、距离雾、渐变天空和云。
>
> 当前生产 SOF：
> `hardware/gpu_quartus/output_files/gpu_bridge_gate.sof`，
> SHA-256 `2C7CB5FED6E02DD9BDEA343970D557C45AA71B5F5BD52F95FE935B0A5DFE06BB`。
> 当前 Stage1 BIN SHA-256：
> `57B43776E5A689562B65B6A627EDC0F52739FB9812B5B2832C89F55A87510840`。
> 当前相机在 640×480 下约为 74° 垂直、90° 水平 FOV；固定出生点位于开阔
> 道路上，朝向带门窗和砖屋顶的房屋。W/S/A/D、四个方向键在主机控制自测和
> PS/2 make/break RTL 仿真中均有覆盖。
> 五组 RTL 仿真和两组 Stage1 主机预览在本次修改后均通过。Quartus 最新
> 编译使用 61% block-memory bits、78% RAM blocks；GPU 100 MHz 最差 setup
> slack 只有约 +0.102 ns，因此不要在没有重新做完整时序收敛的情况下继续堆 RTL。
>
> 本文后续凡出现“Stage1 不读输入”“FRONT_BUFFER 未使用”“DDR framebuffer
> 尚未落实”“320×240 像素倍增”等内容，均属于旧架构历史记录，不再代表当前源码。
>
> **2026-07-26 23:19 实机更新：** 上述 SOF 已通过 USB-Blaster 易失配置。
> Stage0 实机通过 1 GiB DDR、LWH2F、F2SDRAM、命令环、RGB565/Z raster 和
> VGA scanout 全部门禁，24 个扫描帧无 underrun。最新 Stage1 已校验写入
> `0x01000000` 并连续运行；10 秒审计得到 `frames=18`、mailbox fault=0、
> GPU head=tail=1644000、GPU fault=0、PS/2 error=0。功能链路已通过，但约
> 1.8 游戏帧/秒偏低，后续应在保留 90° 水平 FOV 的前提下降低近景子块细分
> 或合并可见面，而不是重新缩窄视角。
>
> **四象限软件/GPU 隔离测试：** `jtag_gpu_color_quad_test.cfg` 在 CPU halt
> 状态下直接提交四组 CLEAR、TRIANGLE、FLUSH 命令，板上命令执行结果为
> head=tail、fault=0、underrun=0。随后从 `0x20000000` 导出的完整 614400 B
> RGB565 framebuffer 精确显示：左上红、右上绿、左下蓝、右下黄，每象限一个
> 白三角形。原始 dump SHA-256：
> `C03A50D5451A70954E868C92BE82F3ED271AA82123C64482CA338D0805C64160`。
> 因而软件命令、DDR ring、PL raster 和 tile flush 已被实机证明；若物理屏幕
> 与该 dump 不同，故障范围只剩 DDR scanout、VGA 输出寄存器/时序或 DAC/显示器。

> 文档版本：2026-07-26  
> 工程根目录：`C:\Users\minga\Desktop\vps\de1soc_baremetal_voxel_gpu`  
> 目标读者：接手本工程继续开发、编译、仿真和上板验证的 AI  
> 当前最终目标：在 DE1-SoC 上实现可操作的、Minecraft Classic 风格的裸机方块游戏克隆

---

## 0. 接手后先读这里

这是一个从零建立的 **Cyclone V HPS 裸机程序 + FPGA 可编程光栅 GPU** 工程。它不运行
Linux、U-Boot 或桌面系统，也不依赖 TF 卡启动。Cortex-A9 负责世界、相机、几何生成和
命令提交；PL 负责从 HPS DDR 取命令、三角形光栅化、深度测试和 VGA 扫描输出。

当前工程已经完成并验证了：

- 全新 HPS/DDR Platform Designer 系统；
- 1 GiB HPS DDR3 初始化和物理板全地址跨度测试；
- LWH2F 控制寄存器访问；
- PL 通过 128 位 F2SDRAM 端口读写 HPS DDR；
- DDR 环形命令队列；
- RGB565 三角形光栅化和 16 位 Z-buffer；
- 320×240 内部画面，2×放大成 640×480 VGA；
- HPS 裸机 Stage1 在 DDR 中持续生成场景命令；
- KEY、SW 和 PS/2 键盘输入 RTL、CSR 和引脚集成；
- RTL 回归、完整 Quartus 编译和多角时序收敛。

当前尚未完成：

- 最新“输入版”SOF 的完整上板回归；
- Stage1 对输入 CSR 的读取；
- 可移动第一人称相机、碰撞和重力；
- Minecraft 式区块、方块破坏/放置、物品栏、纹理、存档；
- 任何网络协议或以太网控制。

**非常重要的当前硬件状态：** 最新输入版 SOF 已经通过 JTAG 配置到 FPGA，但当时旧
Stage1 仍在访问 HPS-FPGA 桥。重配 PL 后 Cortex-A9 卡在未完成的桥事务上，OpenOCD 无法
halt。需要用户在板上先按 `KEY7`（`HPS_WARM_RST_N`）；若仍无效，按 `KEY5`
（`HPS_RESET_N`）。恢复前不要反复重配 SOF。

---

## 1. 项目边界和基本原则

### 1.1 目标硬件

| 项目 | 值 |
|---|---|
| 开发板 | Terasic DE1-SoC，按 Rev.F/G/H 兼容引脚资料设计 |
| Quartus 器件 | `5CSEMA5F31C6` |
| HPS | 双核 ARM Cortex-A9，本工程只使用 CPU0 |
| HPS DDR | 1 GiB，32 位 DDR3，400 MHz 内存时钟 |
| FPGA 输出 | 板载 ADV7123 VGA DAC |
| 输入 | FPGA 侧 `KEY[3:0]`、`SW[9:0]`、PS/2 键盘 |
| JTAG | HPS TAP `0x4BA00477`，FPGA TAP `0x02D120DD` |

在执行持久化或更改引脚的操作前，应再次由用户确认 PCB 修订号。工程当前只进行 `.sof`
易失配置，不写配置 Flash。

### 1.2 运行边界

- 不使用 Linux。
- 不使用 U-Boot 运行时。
- 不使用旧 preloader、SPL、SFP、DTB、内核或 TF 镜像。
- 不访问 TF 卡或任何非易失存储。
- Stage0 的低层 HPS 时钟、IOCSR、pinmux 和 DDR 代码来自官方
  `u-boot-socfpga-ACDS20.1STD` 源码，但入口程序和构建产物是本工程重新生成的。
- 程序通过 USB-Blaster/JTAG 临时加载。

因此，**板卡没有 IP 地址，也不能 ping/SSH**。远程 Windows 主机只是 USB-Blaster 的
线缆主机，不是板卡的软件运行环境。

### 1.3 不可复用的旧工程

不要从下列旧方向复制任何生成物：

- Doom/Linux 工程；
- 旧 HPS handoff；
- 旧 preloader/SPL/SFP/U-Boot；
- 旧 TF 卡镜像；
- 与当前 `gpu_system.qsys` 不匹配的 QIP、SOPCINFO 或头文件。

旧工程只能作为失败记录，不能作为本工程输入。

---

## 2. 当前系统架构

```text
PS/2、KEY、SW
      │
      ▼
+---------------------- FPGA / PL -----------------------+
| input controller → LWH2F CSR                           |
|                                                        |
| HPS DDR ─F2SDRAM→ command processor → raster core      |
|                                  │                     |
|                                  ├─ 320×240 RGB565 RAM |
|                                  └─ 320×240 Z16 RAM    |
|                                           │            |
|                                    VGA scanout         |
+-------------------------------------------│------------+
                                            ▼
                                    640×480 VGA DAC

                    ▲
                    │ LWH2F CSR + DDR command ring
                    │
+------------------- HPS / Cortex-A9 --------------------+
| Stage0：时钟、IO、DDR 校准、桥和 GPU 自检              |
| Stage1：世界/相机/投影/三角形命令生成                  |
| 1 GiB DDR：Stage1、命令环、未来世界/网格/纹理数据      |
+--------------------------------------------------------+
```

### 2.1 时钟与复位

- HPS `h2f_user0_clock` 为 PL GPU 提供 100 MHz 时钟。
- GPU CSR、命令处理、F2SDRAM master、光栅器和输入控制器均在该 100 MHz 域。
- VGA 模块用 2 位 phase 计数器将 100 MHz 分频为 25 MHz `VGA_CLK`。
- VGA 使用标准 640×480@约 60 Hz 时序：800×525 总周期。
- 内部 320×240 framebuffer 以 X、Y 各复制 2 倍的方式输出为 640×480。
- KEY、SW、PS/2 均相对 100 MHz 异步；输入控制器内含同步器，SDC 在端口到同步器边界
  使用 false path。

### 2.2 HPS 与 PL 的分工

HPS/Cortex-A9：

- 完成 HPS 时钟、专用 IO 和 DDR3 初始化；
- 释放并映射 HPS-FPGA 桥；
- 在 DDR 中生成 GPU 命令；
- 未来负责世界逻辑、玩家控制、碰撞、区块和网格生成。

PL：

- 暴露 LWH2F CSR；
- 通过 128 位 F2SDRAM Avalon-MM master 读取命令；
- 执行 CLEAR 和三角形绘制；
- 执行边函数覆盖判断、平面深度插值和 Z-test；
- 保存片上颜色/深度缓冲并连续输出 VGA；
- 采集按键、拨码和 PS/2 Set-2 扫描码。

### 2.3 当前 GPU 不是通用 GPU

它是一个固定功能、命令驱动的光栅器，不具备：

- shader；
- 浮点流水线；
- 硬件纹理采样；
- 透视正确纹理插值；
- blending；
- GPU 侧顶点变换；
- GPU 侧区块/网格生成。

当前几何变换和投影在 Cortex-A9 上以定点数完成。PL 只接收屏幕空间三角形和深度平面。

---

## 3. 工程目录和源码真相

```text
de1soc_baremetal_voxel_gpu/
├─ README.md                         旧进度摘要，部分哈希已过期
├─ AI_HANDOFF_MANUAL.md              本文档，接手入口
├─ .learnings/
│  ├─ ERRORS.md                      必须阅读的历史错误和防复发规则
│  └─ LEARNINGS.md
├─ docs/
│  ├─ GPU_ABI.md                     ABI 设计文档，部分未来规划尚未实现
│  ├─ DDR_STAGE0_STATUS.md            已完成物理验证记录，最新 SOF 哈希已过期
│  └─ OFFICIAL_BASIS.md              DDR 和官方资料依据
├─ hardware/
│  ├─ rtl/                           手写 RTL，源码真相
│  ├─ sim/                           自检 testbench 和生成的 .vvp
│  ├─ ip/voxel_gpu_shell/            自定义 Platform Designer 组件描述
│  ├─ gpu_system/
│  │  ├─ gpu_system.qsys             当前 HPS+GPU 系统源码
│  │  └─ generated/                  可重新生成，不应手改
│  └─ gpu_quartus/
│     ├─ gpu_bridge_gate.qpf/.qsf     当前生产 Quartus 工程
│     ├─ gpu_bridge_top.v             顶层
│     ├─ vga_output.sdc               当前时序约束
│     └─ output_files/                编译报告与最新 SOF
├─ software/
│  ├─ ddr_stage0/
│  │  ├─ stage0_board_init.c          Stage0 自定义入口/自检
│  │  └─ build_voxel_scene/           当前 GPU gate Stage0 产物
│  └─ stage1/
│     ├─ start.S                      栈和 BSS 初始化
│     ├─ stage1.ld                    链接到 0x01000000
│     ├─ stage1.c                     当前场景命令生成器
│     └─ build/                       Stage1 ELF/BIN/MAP
├─ scripts/                           构建、仿真、Qsys、时序、JTAG、远程脚本
├─ tools/
│  └─ rasterize_commands.py           与 PL 规则一致的主机参考光栅器
└─ official_sources/                  官方手册、原理图和官方源代码证据
```

### 3.1 哪些文件可以直接修改

优先修改：

- `hardware/rtl/*.sv`
- `hardware/sim/tb_*.sv`
- `hardware/ip/voxel_gpu_shell/voxel_gpu_shell_hw.tcl`
- `scripts/create_gpu_system.tcl`
- `hardware/gpu_quartus/gpu_bridge_top.v`
- `hardware/gpu_quartus/gpu_bridge_gate.qsf`
- `hardware/gpu_quartus/vga_output.sdc`
- `software/ddr_stage0/stage0_board_init.c`
- `software/stage1/start.S`
- `software/stage1/stage1.c`
- `software/stage1/stage1.ld`
- 构建、测试和 JTAG 脚本。

不要直接修改：

- `hardware/gpu_system/generated/**`
- Quartus `db/`、`incremental_db/`；
- `output_files/*.rpt`、`.sof` 等生成物；
- `software/**/build*/` 内的 ELF/BIN/MAP。

修改 Qsys 源或组件描述后应重新生成，而不是修补生成 HDL。

---

## 4. 工具和执行拓扑

### 4.1 本地 Windows 构建机

| 工具 | 路径/版本 |
|---|---|
| Quartus Prime Lite | `E:\intelFPGA_lite\25.1\quartus` |
| 实际报告版本 | 25.1std.0 Build 1129，Lite Edition |
| Platform Designer | `E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin` |
| Icarus Verilog | `E:\Tools\iverilog\bin\iverilog.exe` |
| VVP | `E:\Tools\iverilog\bin\vvp.exe` |
| ARM GCC | WSL 内 `arm-none-eabi-*` |

Quartus 25.1 的最终报告日期为 2026-07-26，器件支持和完整编译已通过。

### 4.2 远程线缆主机

| 项目 | 值 |
|---|---|
| 地址 | `192.168.1.143` |
| 用户 | `viva` |
| 远程 Quartus | `C:\FPGA\intelFPGA_lite\25.1\quartus` |
| 部署目录 | `C:\Users\viva\de1soc_gpu_gate` |
| USB-Blaster | 连接在远程 Windows 主机 |

密码属于凭据，不得写入工程、脚本、命令参数或日志。使用 SSH key、系统凭据设施，或只在
当前进程设置环境变量：

```powershell
$env:FPGA_SSH_PASSWORD = '<由用户在会话外提供>'
```

本地上传脚本：

```powershell
python .\scripts\remote_upload.py <本地文件> <远程目标路径>
```

复杂远程 PowerShell 应上传为 `.ps1` 后使用 `-File` 执行，不要在 SSH、cmd 和
PowerShell 之间堆叠多层引号。

---

## 5. HPS DDR 和软件内存布局

### 5.1 已使用区域

| 地址 | 大小 | 当前用途 |
|---:|---:|---|
| `0xFFFF0000` | 最多 64 KiB | JTAG 加载的 OCRAM Stage0 |
| `0x00101000` | 64 B | Stage0 DDR/GPU 自检报告 |
| `0x01000000` | 8 MiB 预留 | Stage1 裸机运行时 |
| `0x02000000` | 4 MiB | GPU 命令环 |
| `0x10000000` | 64 B+ | F2SDRAM DMA 自检窗口 |
| `0xFFD08094` | 12 B | Stage0/Stage1 mailbox |
| `0xFF200000` | 64 KiB aperture | LWH2F GPU CSR |

Stage1 栈顶当前为 `0x01800000`，入口在 `0x01000000`，启动代码必须清零
`__bss_start__..__bss_end__`。

### 5.2 规划但尚未落实的区域

`docs/GPU_ABI.md` 还规划了顶点/索引、纹理、世界/区块、DDR framebuffer 和 tile scratch
区域。当前 RTL 的颜色和深度 framebuffer 实际位于 **PL 片上 RAM**，不是
`0x20000000` 等 DDR 地址。CSR 中的 FRONT/BACK/DEPTH 地址寄存器目前只是保留寄存器，
没有连接到实际 scanout。

另一个 AI 不得把规划地址误称为已实现功能。

### 5.3 DDR 初始化

当前 HPS 参数：

- 1 GiB；
- 两颗 x16 DDR3 构成 32 位数据总线；
- 15 row、10 column、3 bank、1 rank；
- DDR 时钟 400 MHz；
- MPU 目标时钟 800 MHz；
- CL6、CWL5；
- `tRCD=13.5 ns`、`tRP=13.5 ns`、`tRAS=36 ns`；
- `tRFC=260 ns`、`tREFI=7.8 us`；
- `tFAW=50 ns`、`tRRD=10 ns`、`tWR=15 ns`、`tRTP=10 ns`。

依据见 `docs/OFFICIAL_BASIS.md`。不得从相似开发板猜测 DDR 参数。

---

## 6. GPU CSR ABI

CSR 基址为 `0xFF200000`。RTL 的 `csr_address` 以 32 位 word 为单位，CPU 侧字节偏移为
word 编号乘 4。

| 字节偏移 | 名称 | 访问 | 当前语义 |
|---:|---|---|---|
| `0x000` | `HW_ID` | R | `0x56475831`，ASCII `VGX1` |
| `0x004` | `ABI_VERSION` | R | `0x00010000` |
| `0x008` | `CAPS` | R | `0x00000007`：DMA、ring、raster |
| `0x00C` | `STATUS` | R | bit0 ready、bit1 DMA busy、bit2 fault |
| `0x010` | `CONTROL` | W | bit0 清 fault 并停止命令处理 |
| `0x014` | `FAULT_CODE` | R | 锁存 fault |
| `0x018` | `FAULT_ADDRESS` | R | fault 地址 |
| `0x020` | `RING_BASE` | RW | 默认 `0x02000000` |
| `0x024` | `RING_SIZE` | RW | 默认 `0x00400000` |
| `0x028` | `RING_HEAD` | R | PL 消费偏移 |
| `0x02C` | `RING_TAIL` | RW | ARM 生产偏移 |
| `0x030` | `DOORBELL` | W | 任意写使能命令消费 |
| `0x040` | `FRONT_BUFFER` | RW | 预留，当前未驱动片上 framebuffer |
| `0x044` | `BACK_BUFFER` | RW | 预留 |
| `0x048` | `DEPTH_BUFFER` | RW | 预留 |
| `0x04C` | `FRAME_COUNTER` | R | 当前没有 PRESENT 路径驱动 |
| `0x080` | `DMA_TEST_ADDRESS` | RW | F2SDRAM 测试地址 |
| `0x084` | `DMA_TEST_BEATS` | RW | 128 位 beat 数 |
| `0x088`..`0x094` | `DMA_TEST_PATTERN0..3` | RW | 128 位填充值 |
| `0x098` | `DMA_TEST_CONTROL` | W | bit0 启动填充 |
| `0x09C` | `DMA_TEST_COMPLETED` | R | 已完成 beat 数 |
| `0x0C0` | `DEBUG_PIXEL_ADDRESS` | RW | 线性像素下标 |
| `0x0C4` | `DEBUG_PIXEL_COLOR` | R | RGB565 |
| `0x0C8` | `DEBUG_PIXEL_DEPTH` | R | Z16 |
| `0x0CC` | `RASTER_PIXELS_WRITTEN` | R | 清屏/绘制写计数 |
| `0x0D0` | `INPUT_STATE` | R | 键盘、KEY、SW 状态 |
| `0x0D4` | `INPUT_SCAN` | R | 最后一个 PS/2 扫描码 |
| `0x0D8` | `INPUT_EVENTS` | R | 接收事件计数，低 16 位 |
| `0x0DC` | `INPUT_ERRORS` | R | 帧/奇偶错误计数，低 16 位 |

### 6.1 Fault code

| 值 | 含义 |
|---:|---|
| `0x00000000` | 无 fault |
| `0x00000001` | DMA 参数非法 |
| `0x00000002` | DMA/命令忙时又启动 DMA |
| `0x00000010` | ring 配置非法 |
| `0x00000011` | 命令长度不是 1 或 2 个 16-byte beat |

### 6.2 输入状态位

`INPUT_STATE`：

| 位 | 输入 |
|---:|---|
| 0 | W |
| 1 | S |
| 2 | A |
| 3 | D |
| 4 | Space |
| 5 | E |
| 6 | Q |
| 7 | Shift（左右 Shift） |
| 8 | Left Arrow |
| 9 | Right Arrow |
| 10 | Up Arrow |
| 11 | Down Arrow |
| 12..15 | KEY0..KEY3，按下为 1 |
| 16..25 | SW0..SW9 |

PS/2 接收器解析 Set-2 make/break，支持 `E0` 扩展码和 `F0` break 前缀。当前没有鼠标。

---

## 7. 命令环和已实现命令

### 7.1 环规则

- 默认物理基址 `0x02000000`。
- 默认大小 4 MiB，必须是 2 的幂且至少 16 B。
- base、head、tail 必须 16 B 对齐。
- head/tail 是相对 ring base 的 byte offset。
- 每次 DDR 读取为 128 bit。
- 命令只能是 16 B 或 32 B。
- word0 bits `[7:0]` 是 opcode，bits `[31:16]` 是 16-byte beat 数。
- Cortex-A9 先写命令数据，再写 `RING_TAIL`，最后写 `DOORBELL`。
- 当前 CPU cache/MMU 关闭，因此没有 cache flush 问题；以后启用 cache 时必须加入明确的
  clean/barrier。

### 7.2 CLEAR，opcode `0x03`，16 bytes

| 字节 | 内容 |
|---:|---|
| 0..3 | `0x00010003` |
| 4..5 | RGB565 clear color |
| 6..7 | 16-bit clear depth，通常 `0xFFFF` |
| 8..15 | 保留 |

CLEAR 顺序写完 320×240 的颜色和深度 RAM，并把 `pixels_written` 从 0 开始计数。

### 7.3 TRIANGLE，opcode `0x20`，32 bytes

| 字节 | 内容 |
|---:|---|
| 0..3 | `0x00020020` |
| 4..5 / 6..7 | signed 16-bit `x0 / y0` |
| 8..9 / 10..11 | signed 16-bit `x1 / y1` |
| 12..13 / 14..15 | signed 16-bit `x2 / y2` |
| 16..19 | signed 16.16 `depth_origin` |
| 20..23 | signed 16.16 `depth_dx` |
| 24..27 | signed 16.16 `depth_dy` |
| 28..29 | RGB565 color |
| 30..31 | 保留 |

当前 Stage1 只使用常深度三角形：`depth_origin=depth<<16`，`depth_dx=0`，
`depth_dy=0`。

光栅规则：

- 包围盒裁剪到 0..319、0..239；
- 以三个 edge function 判断内部；
- 正负绕序均支持；
- 候选深度严格小于已存深度时写入；
- 零面积三角形不产生有效像素；
- RGB565 与 Z16 同址写入。

`docs/GPU_ABI.md` 中的 SET_TARGETS、SET_VIEWPORT、纹理、DRAW_INDEXED、PRESENT 等
是演进方向，当前 RTL **没有实现**。

---

## 8. VGA 和 framebuffer

- 内部分辨率：320×240。
- 颜色：RGB565，`76800 × 16 bit`。
- 深度：unsigned Z16，`76800 × 16 bit`。
- 两块 RAM 合计 `2,457,600 bit`。
- 输出时序：640×480，25 MHz pixel clock。
- 每个内部像素复制为 2×2 VGA 像素。
- RGB565 扩展为 8:8:8 后送 ADV7123。
- HS 低有效区间 656..751。
- VS 低有效区间 490..491。

片上 RAM 已占全部 block memory bits 的 60%，RAM block 数占 77%。继续增加片上纹理、
双 framebuffer 或更高内部清晰度前，必须先做资源预算。更实用的演进方向是让颜色/深度
或纹理数据进入 HPS DDR，但这会显著改变带宽、仲裁和 scanout 架构。

---

## 9. 输入硬件和官方引脚

| 端口 | 引脚 |
|---|---|
| KEY0..3 | AA14、AA15、W15、Y16 |
| SW0..9 | AB12、AC12、AF9、AF10、AD11、AD12、AE11、AC9、AD10、AE12 |
| PS2_CLK | AD7 |
| PS2_DAT | AE7 |

全部使用 `3.3-V LVTTL`。KEY 为低有效且板上已做 Schmitt/debounce；SW 未 debounce。

需要注意：用户曾提到板上 `KEY7` 和 `KEY5`，这两个名称是板上 HPS 专用复位按键，不是
FPGA 顶层 `KEY[3:0]` 数组的一部分。

---

## 10. 从干净源码重建

以下命令默认在工程根目录执行：

```powershell
Set-Location 'C:\Users\minga\Desktop\vps\de1soc_baremetal_voxel_gpu'
```

### 10.1 运行全部手写 RTL 回归

```powershell
& .\scripts\run_command_sim.ps1
& .\scripts\run_raster_sim.ps1
& .\scripts\run_shell_sim.ps1
& .\scripts\run_vga_sim.ps1
& .\scripts\run_input_sim.ps1
```

期望 marker：

```text
VOXEL_COMMAND_PROCESSOR_SIM_PASS commands=2
VOXEL_RASTER_CORE_SIM_PASS pixels_written=834
VOXEL_GPU_SHELL_SIM_PASS accepted=4
VOXEL_VGA_SCANOUT_SIM_PASS pixel_edges=1600
VOXEL_INPUT_CONTROLLER_SIM_PASS events=5
```

Icarus 对 `always_*` constant select 的提示是已知模拟器限制；Quartus 已成功综合。任何
`$fatal`、超时或非零退出均视为失败。

### 10.2 生成 Platform Designer 源系统

自定义 IP 搜索路径必须使用正斜杠和递归 `/**/*`。遗漏该参数可能静默生成 HPS-only 系统：

```powershell
$qsysScript = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-script.exe'
$search = 'C:/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu/hardware/ip/**/*,$'

& $qsysScript `
  --search-path=$search `
  --script='C:/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu/scripts/create_gpu_system.tcl'
```

输出：

```text
hardware/gpu_system/gpu_system.qsys
```

生成后必须做内容 gate，至少确认：

- 存在 `gpu` instance；
- 存在 `input` export；
- 存在 `h2f_lw_axi_master -> gpu.csr`；
- 存在 `gpu.ddr_master -> f2h_sdram0_data`。

`qsys-script` 可能在 exit code 0 时输出 `Device family can not be determined`。不能只凭
进程退出码判定成功。

### 10.3 生成 Qsys 综合 HDL

```powershell
$qsysGenerate = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-generate.exe'
$qsys = 'C:/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu/hardware/gpu_system/gpu_system.qsys'
$out = 'C:/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu/hardware/gpu_system/generated/synthesis'

& $qsysGenerate $qsys `
  --search-path=$search `
  --family='Cyclone V' `
  --part=5CSEMA5F31C6 `
  --synthesis=VERILOG `
  --output-directory=$out
```

Quartus 工具会再增加一层 `synthesis`，当前 QSF 指向：

```text
hardware/gpu_system/generated/synthesis/synthesis/gpu_system.qip
```

应要求生成约 23 个 module，并检查 QIP 存在。完整 HPS 生成可能超过 120 秒，给至少
5 分钟；若外层超时但子进程仍在运行，不要同时启动第二个生成器。

### 10.4 完整 Quartus 编译

```powershell
Set-Location .\hardware\gpu_quartus
& 'E:\intelFPGA_lite\25.1\quartus\bin64\quartus_sh.exe' `
  --flow compile gpu_bridge_gate
```

预期输出：

```text
hardware/gpu_quartus/output_files/gpu_bridge_gate.sof
```

完整 HPS+GPU 编译约 6–15 分钟，给 15 分钟以上超时。成功退出后仍需审查：

- map、fit、asm、sta 全部 successful；
- device/top/revision 正确；
- 两块 76800×16 Simple Dual Port RAM；
- 没有 RAM 被优化掉或复制成三份；
- setup/hold/recovery/removal/min pulse 全部正 slack；
- 无意外 unconstrained path；
- 异步输入 false path 只覆盖端口到同步边界。

### 10.5 生成专用时序报告

```powershell
Set-Location .\hardware\gpu_quartus
& 'E:\intelFPGA_lite\25.1\quartus\bin64\quartus_sta.exe' `
  -t '..\..\scripts\report_gpu_timing.tcl'
```

输出：

- `output_files/gpu_user0_setup_paths.rpt`
- `output_files/vga_output_setup_paths.rpt`
- `output_files/vga_output_hold_paths.rpt`

不要把 `quartus_map` 的 `--read_settings_files` 选项复制给 `quartus_sta`。

### 10.6 构建 Stage1

```powershell
wsl bash -lc `
  "/mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu/scripts/build_stage1.sh"
```

输出：

- `software/stage1/build/stage1.elf`
- `software/stage1/build/stage1.bin`
- `software/stage1/build/stage1.map`

链接地址必须为 `0x01000000`，栈顶 `0x01800000`，BSS 必须由 `start.S` 清零。

### 10.7 构建 Stage0

Stage0 使用 WSL 内官方 ACDS20.1 U-Boot 低层代码。构建脚本接口：

```text
scripts/build_ddr_stage0.sh \
  <fresh-qts-dir> \
  <stage0-c> \
  <artifact-output-dir> \
  <official-source.tar> \
  <build-id>
```

它只在可丢弃的 WSL 源副本中替换入口 `spl_gen5.c`，并复制 fresh QTS handoff 头文件。
不要直接在 Windows 官方源目录上构建，因为 CRLF 会破坏旧 shell 脚本。

如果只修改游戏 Stage1 而未改变 HPS 初始化、桥或 GPU gate，不必重建 Stage0。

---

## 11. 主机预览，不用每次上板

`software/stage1/stage1.c` 支持 `HOST_PREVIEW`，可以把该帧的确切命令流导出到文件。
`tools/rasterize_commands.py` 按 PL 的 edge/depth 规则把命令流还原为 PNG。

这套预览适合检查：

- 相机 pitch/yaw；
- horizon 位置；
- 三角形绕序；
- 画面是否覆盖完整屏幕；
- 深度遮挡；
- Minecraft 场景构图。

它不能替代：

- Platform Designer 连接；
- DDR/F2SDRAM 实机事务；
- VGA 模拟时序和外部 DAC；
- Quartus 资源/时序；
- PS/2 实机电气和扫描码验证。

现有 `tools/scene_final_v2.png` 只是早期渲染器验证图，不是当前目标中的 Minecraft 游戏。

---

## 12. 当前编译产物和证据

### 12.1 最新源和产物

| 文件 | 大小 | SHA-256 |
|---|---:|---|
| `hardware/gpu_system/gpu_system.qsys` | 以文件为准 | `860E267A3EEE7B0F2B0C151EEC1E11E879A0C418ACBD74545083D82C742D6ABC` |
| `hardware/gpu_quartus/output_files/gpu_bridge_gate.sof` | 7,342,952 B | `08E876301BF423B816C8AA4BF1B472E93C0270EA86FE0420303861A48CC45E31` |
| `software/ddr_stage0/build_voxel_scene/ddr_stage0.bin` | 54,070 B | `5AE345EE5D72E8AEC95E6156C4CD1D15DE1D0D7D8E93CBF763437457D2EF6E3F` |
| `software/stage1/build/stage1.bin` | 5,292 B | `09EC94126F8D4251BB8D72F24AC9B59C01634B335EAFB00B0D533C5D3B28FBFC` |

注意：Stage0 的 54,070 B 仍小于 64 KiB OCRAM，但已接近上限。增加功能前检查 ELF section
和 OpenOCD work area 冲突。

### 12.2 最新 Quartus 资源

来自 2026-07-26 17:50 的完整编译：

| 资源 | 使用 |
|---|---:|
| ALM | 1,772 / 32,070（6%） |
| Registers | 2,127 |
| Pins | 117 / 457（26%） |
| Block memory bits | 2,457,600 / 4,065,280（60%） |
| RAM blocks | 304 / 397（77%） |
| DSP blocks | 8 / 87（9%） |
| DLL | 1 / 4 |

### 12.3 最新时序

Slow 1100 mV 85°C：

| 域/检查 | Slack |
|---|---:|
| GPU 100 MHz setup | +1.330 ns |
| GPU 100 MHz hold | +0.217 ns |
| VGA setup | +33.787 ns |
| VGA hold | +6.045 ns |
| DDR AFI setup | +1.730 ns |
| DDR AFI hold | +0.143 ns |

四个分析 corner 的 setup、hold、recovery、removal 和 minimum pulse width 均为正，TNS
均为 0。全局最小已见 margin 为 Fast 0°C DDR hold +0.077 ns，因此不能随意扰动 HPS DDR
相关约束或布局。

### 12.4 物理板已经证明的旧 gate

这些结果在输入控制器加入前已在同一架构上通过：

```text
DDR_STAGE0_MAILBOX magic=0x44524454 status=0x600D600D
DDR_STAGE0_REPORT checks=34551 ddr_bytes=0x40000000

GPU_GATE_CSR hw_id=0x56475831 abi=0x00010000
GPU_GATE_DMA completed=4 fault=0x00000000
GPU_RASTER_REPORT head=48 pixels=77031
inside=F800/1000 outside=001F/FFFF
GPU_GATE_FULL_HARDWARE_PASS
```

场景读取也曾通过：

```text
head=tail=1824
fault=0
sky=5D9F/FFFF
grass=4D45/5000
path=D5AD/3700
tree=2445/2100
house=A406/2400
```

用户确认旧场景 VGA 能显示。Stage1 也曾在 10 秒窗口持续运行，ring head/tail 相等且
GPU fault 为 0。

这些证据证明基础架构，但不等于最新输入版 SOF 已完成物理回归。

---

## 13. 当前硬件阻塞和恢复步骤

### 13.1 原因

旧 Stage1 在 DDR 中不断提交命令，并通过 LWH2F/F2SDRAM 与 PL 交互。在 CPU 未 halt 时
重新配置 FPGA，原桥 slave/master 被替换，CPU 卡在一个不再完成的桥事务上。

症状：

- 新 SOF 配置成功；
- OpenOCD 无法 halt CPU0；
- 出现 `timeout waiting for DSCR bit change` / `Error waiting for halt`；
- DSCR 未进入 halted；
- MEM-AP warm-reset 尝试出现 `JTAG-DP STICKY ERROR`。

### 13.2 需要用户做的物理动作

1. 按板上 `KEY7`：`HPS_WARM_RST_N`。
2. 若 OpenOCD 仍不能 halt，按 `KEY5`：`HPS_RESET_N` 冷复位。
3. 若仍不行，板卡完整断电再上电。

这些动作只复位 HPS；断电会同时清除易失 SOF。

### 13.3 恢复后的安全顺序

1. 运行 `jtagconfig`，确认 HPS `4BA00477` 和 FPGA `02D120DD` 都在。
2. 先用 OpenOCD halt CPU0，并确认 halt 真正成功。
3. 若 FPGA 仍保留最新 SOF，可直接运行 Stage0 gate。
4. 若需要重配 SOF，必须在 CPU 已 halt 的状态下执行。
5. 加载并运行 Stage0，验证 DDR、LWH2F、F2SDRAM、命令、raster 和输入 CSR。
6. 只有 Stage0 gate 完全通过后再加载 Stage1。
7. 以后每次重配 SOF前，先 halt Stage1，再读取 PC/DSCR 确认已停。

已有 `scripts/jtag_force_hps_warm_reset.cfg` 可作为软件复位实验，但此前 MEM-AP 处于
sticky error，不能替代物理复位。

### 13.4 不要相信旧复位脚本的 PASS 字符串

远程机上的旧 `C:\Users\viva\jtag_ordered_reset_v8.cfg` 对 halted 状态检查过松，即使
DSCR 未 halted 也可能打印 PASS。以真实 OpenOCD halt 成功、PC/寄存器可读取为准。

---

## 14. 远程上板流程

### 14.1 远程目录应包含

```text
C:\Users\viva\de1soc_gpu_gate\
├─ gpu_bridge_gate.sof
├─ ddr_stage0.bin
├─ stage1.bin
├─ jtag_run_gpu_gate.cfg
├─ jtag_load_stage1.cfg
├─ jtag_force_hps_warm_reset.cfg
└─ remote_run_gpu_gate.ps1
```

每次上传后在两端比较 SHA-256。不能因为文件名相同就假定产物匹配。

### 14.2 扫描链

远程：

```powershell
& 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\jtagconfig.exe'
& 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\quartus_pgm.exe' `
  -c 1 -m JTAG -a
```

预期同时看到：

- HPS `4BA00477`
- FPGA `02D120DD`

当前链顺序按远程脚本为 HPS 在前、FPGA 在后，SOF 使用 `@2`。

### 14.3 GPU gate runner

**只有 CPU 已 halt 或刚完成可靠 HPS 复位时**才运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File C:\Users\viva\de1soc_gpu_gate\remote_run_gpu_gate.ps1 `
  -ExpectedSofSha256 08E876301BF423B816C8AA4BF1B472E93C0270EA86FE0420303861A48CC45E31 `
  -ExpectedBinSha256 5AE345EE5D72E8AEC95E6156C4CD1D15DE1D0D7D8E93CBF763437457D2EF6E3F
```

该 runner 当前会先编程 SOF，再用 OpenOCD 跑 Stage0。因为 ERR-052，接手 AI 最好把它
改成两个显式阶段：

1. `halt_and_verify_hps.ps1`
2. `program_sof_and_run_stage0.ps1`

并让第 2 阶段在没有 halt 证据时直接拒绝执行。

### 14.4 Stage0 期望输出

`jtag_run_gpu_gate.cfg` 当前读取 56 个 CSR，包含：

```text
GPU_INPUT state=0x........ scan=0x.. events=... errors=...
```

最终至少应出现：

```text
GPU_GATE_LWH2F_CSR_PASS
GPU_GATE_F2SDRAM_DMA_PASS
GPU_GATE_DDR_COMMAND_RING_PASS
GPU_GATE_RASTER_COLOR_DEPTH_PASS
GPU_GATE_FULL_HARDWARE_PASS
```

首次输入物理 gate 可先记录 idle 状态，再让用户按 KEY、切 SW、按 W/A/S/D，重复只读
CSR。需要确认 event_count 增长、last_scan_code 合理、error_count 不异常增加。

### 14.5 加载 Stage1

Stage0 gate 通过后：

```powershell
& 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe' `
  -f C:\Users\viva\de1soc_gpu_gate\jtag_load_stage1.cfg
```

脚本会：

- halt CPU；
- 将 `stage1.bin` 写到 `0x01000000`；
- verify；
- 设置 Supervisor mode、栈和 PC；
- 运行 10 秒；
- 检查 `VXT1` mailbox、帧数、fault、head/tail；
- 恢复执行。

当前 Stage1 不读输入，运行后仍只显示既定场景。

---

## 15. Minecraft Classic 风格克隆的正确开发方向

用户已经明确否定“旋转立方体”“象征性场景”和当前房屋岛屿演示。最终需求是一个裸机、
可玩的 Minecraft Classic 风格方块世界，不要求兼容 Mojang 原版代码或资源。

### 15.1 最小可玩定义

第一阶段必须同时达到：

- 第一人称视角，不是自动旋转；
- W/A/S/D 移动；
- 方向键或后续鼠标控制 yaw/pitch；
- Space 跳跃，Shift 下蹲或下降；
- 重力和基本方块碰撞；
- 由规则方块组成的地形；
- 天空、草、土、石、树等可辨材料；
- 准星；
- 选中方块轮廓；
- 破坏和放置方块；
- 简单 9 格 hotbar；
- 稳定完整覆盖 320×240 画面；
- GPU 无 fault，ring 不堵塞；
- 画面可持续交互运行。

### 15.2 推荐软件架构

```text
input sample
  → player controller
  → collision/gravity
  → camera matrix
  → chunk visibility
  → visible-face mesh generation
  → triangle command batching
  → GPU ring submit
  → wait/pace
```

建议 Stage1 先实现：

1. `input_state` 轮询；
2. `player_t`：位置、速度、yaw、pitch、grounded；
3. 固定尺寸测试世界，例如 32×16×32；
4. `uint8_t block[x][y][z]`；
5. 只为暴露面生成 quad，每个 quad 两个 triangle；
6. 简单距离裁剪和背面剔除；
7. 固定材质 RGB565，不先做纹理；
8. raycast 选块；
9. break/place；
10. hotbar。

先完成“可玩”，再做纹理和更大区块。

### 15.3 性能约束

当前光栅器以包围盒逐像素扫描，每个候选像素经过多周期状态机。大量细碎三角形会降低
帧率。必须：

- CPU 侧先做 frustum/distance culling；
- 不提交不可见方块内部面；
- 做背面剔除；
- 尽量使用大 quad 而不是每块重复细分；
- 限制视距；
- 监控每帧 command bytes、triangle 数和 `pixels_written`；
- 不让 ring producer 覆盖尚未消费的数据。

可选第二阶段再实现 greedy meshing，以合并相邻同材质方块面。

### 15.4 纹理演进

当前 GPU 只有平色。Minecraft 观感最终需要纹理，但直接加入透视纹理映射会增大 DSP、
RAM 和时序压力。建议顺序：

1. 先用每个面不同平色和顶/侧/底明暗完成可玩 gate；
2. 加小型片上纹理 atlas 或 palette；
3. 为 triangle ABI 增加 `u/z`、`v/z`、`1/z` 插值；
4. 实现 nearest-neighbor sampler；
5. 重新做 RTL 仿真、RAM/DSP 资源和 100 MHz timing gate。

不要在无基准测量时一次性加入完整纹理、光照、雾和大世界。

### 15.5 输入映射建议

| 操作 | 建议输入 |
|---|---|
| 前后左右 | W/S/A/D |
| 转向/抬头低头 | 方向键 |
| 跳跃 | Space |
| 下降/蹲 | Shift |
| 破坏 | E |
| 放置 | Q |
| 备用/模式 | KEY0..KEY3 或 SW |

当前 PS/2 控制器已支持上述键，无需先改 SOF。只需 Stage1 读取 `0xFF2000D0`。

---

## 16. 每次修改的验证门

### 16.1 只改 Stage1

1. 本地主机导出命令；
2. 参考光栅器生成多视角 PNG；
3. WSL 交叉编译；
4. 检查 ELF size/map/BSS；
5. 上传并核对 SHA；
6. 不重配 SOF；
7. halt CPU，加载 Stage1；
8. 检查 mailbox、fault、ring head/tail、视觉和输入。

### 16.2 改 RTL

1. 更新对应 testbench；
2. 跑全部 RTL 回归；
3. 若接口变化，同步更新 `*_hw.tcl`、Qsys Tcl、顶层、QSF、SDC；
4. 重新生成 Qsys；
5. 做 Qsys 内容 gate；
6. 完整 Quartus 编译；
7. 审查 RAM 推断、资源、pins、时序和 unconstrained；
8. 生成并记录 SOF SHA；
9. **先 halt HPS**；
10. JTAG 编程；
11. Stage0 全 gate；
12. 再加载 Stage1。

### 16.3 改 HPS/DDR/Qsys handoff

除上述步骤外必须：

- 重新生成 QTS/handoff；
- 重建 Stage0；
- 检查 OCRAM 大小；
- 重新跑 1 GiB DDR 全测试；
- 重新验证 bridge reset/remap；
- 不得沿用旧 Stage0 哈希。

---

## 17. 故障诊断决策

### 17.1 JTAG 看不到两个 TAP

先查：

- 板子供电；
- USB-Blaster 是否在远程 Windows 枚举；
- jtagd/驱动；
- 远程主机和线缆，而不是修改 FPGA 源码；
- 板卡修订与 JTAG 链顺序。

### 17.2 SOF 可配置但 CPU 不能 halt

优先怀疑 ERR-052：运行中重配 PL 导致桥事务卡死。物理 HPS warm/cold reset，必要时断电。

### 17.3 Stage0 mailbox 不出现

检查：

- CPU 是否在 Abort mode；
- loader 是否设置 `CPSR=0x1D3`；
- SP=`0xFFFFFF00`、PC=`0xFFFF0000`；
- MMU/I/D cache 是否关闭；
- Stage0 是否超过 64 KiB；
- SOF/Qsys/Stage0 handoff 是否同版本。

### 17.4 DDR calibration 失败

不要调整 GPU。检查 HPS DDR 参数、QTS、专用 pin、时钟和 handoff 一致性。

### 17.5 HW_ID/ABI 读错

检查：

- LWH2F reset；
- L3 remap；
- Qsys CSR base；
- 是否加载了匹配的 SOF；
- CPU 是否仍在运行旧程序。

### 17.6 F2SDRAM DMA fault/超时

检查：

- F2SDRAM port 是否在 Qsys 中真实连接；
- bridge reset；
- 地址 16 B 对齐；
- 地址是否在 1 GiB；
- Qsys 是否误生成 HPS-only；
- DDR 是否先校准成功。

### 17.7 图像只有一部分或上下大面积单色

先使用主机参考光栅器判断：

- 如果 PNG 同样错误，问题在相机、投影、裁剪或场景；
- 如果 PNG 正确而显示器错误，查 VGA scanout、QSF pins、VGA 时序、RAM read latency；
- 不要先用“诊断色边框”掩盖问题；
- 检查 horizon 和 pitch 符号；
- 检查显示器是否识别为 640×480。

### 17.8 RAM 利用异常

- 0 bit：framebuffer 可能被优化掉，缺少可观察 sink；
- 3,686,400 bit：Z-buffer 可能因第三端口被复制；
- 无法推断：检查异步读、多 procedural write site 或模拟/综合分支不一致；
- 目标应为两块 76800×16 simple dual-port RAM，总 2,457,600 bit。

### 17.9 Timing 失败

先修真实流水线，不要用无依据 false path/multicycle。历史上深度乘加路径曾达到
-2.265 ns，最终通过拆分 edge 和 depth pipeline 修复。

---

## 18. 必须避免的已知错误

详细证据见 `.learnings/ERRORS.md`。最关键规则：

1. 不带递归 custom-IP search path 运行 Qsys，会静默得到 HPS-only 系统。
2. 不只看 Qsys exit code；还要看内容、生成模块数和 Quartus 综合。
3. 不在 testbench 和综合 RTL 使用不同的 RAM 语义。
4. framebuffer 接口变化时同一修改中更新所有直接实例化 testbench。
5. 不给深度 RAM 建独立第三读端口，否则 Quartus 会复制整块 Z-buffer。
6. 不用错误 multicycle/false path 掩盖实际 GPU 组合路径。
7. 所有 VGA 同步输出必须同时加入外部 setup/hold 约束。
8. freestanding Stage1 必须清 BSS。
9. PowerShell 嵌套 WSL/Bash 时避免提前展开 Bash 的 `$变量`。
10. 远程复杂命令用上传脚本，不在多层 shell 中拼接。
11. 不假设远程目录存在，上传前枚举。
12. 不在 Cortex-A9 仍访问桥时重配 FPGA。

---

## 19. 文档一致性和技术债

当前以下文档包含历史产物哈希或未来设计，不能优先于源码和本文：

- `README.md`
- `docs/DDR_STAGE0_STATUS.md`
- `docs/GPU_ABI.md`

建议接手 AI 在完成输入版物理 gate 后：

1. 更新上述三份文档的最新 SOF 哈希；
2. 在 `GPU_ABI.md` 加入 `0x0D0..0x0DC` 输入 CSR；
3. 把“规划的 DDR framebuffer”与“当前片上 framebuffer”分栏；
4. 建立 `RELEASE_MANIFEST.md`，记录工具、命令、Qsys 哈希、SOF、Stage0、Stage1、
   资源、时序和物理 gate；
5. 给 SOF 增加可读 build ID，避免只靠文件哈希判断板上版本。

---

## 20. 给接手 AI 的立即任务清单

严格按顺序：

1. 阅读本文、`.learnings/ERRORS.md`、`docs/OFFICIAL_BASIS.md`。
2. 确认用户已经按 HPS warm/cold reset，或已完整断电重启。
3. 只读扫描 JTAG 链。
4. halt CPU0 并验证 PC/DSCR；未成功则停止，不重配 SOF。
5. 核对远程 `gpu_bridge_gate.sof` 和 `ddr_stage0.bin` SHA-256。
6. 在 halt 状态下运行最新 GPU gate。
7. 记录 `GPU_INPUT` idle 读数。
8. 让用户按 KEY、切 SW、操作 PS/2 键盘，验证输入 CSR。
9. 修订 JTAG runner，使“halt 验证”成为 SOF 编程的硬门。
10. 修改 Stage1 读取 `INPUT_STATE`，先实现可移动第一人称相机。
11. 用主机预览验证四个方向及 pitch 上下限。
12. 上板只加载新 Stage1，不重配 SOF。
13. 加入方块世界、暴露面生成、碰撞、重力。
14. 加入 raycast break/place 和 hotbar。
15. 达到“最小可玩定义”后，再评估纹理硬件升级。

---

## 21. 完成标准

不得把以下任一项单独称为“Minecraft 克隆完成”：

- 显示一个立方体；
- 自动旋转的方块场景；
- 静态房屋或树；
- 能提交三角形命令；
- 能读取输入寄存器。

本阶段完成必须至少有：

- 用户可控制第一人称视角和移动；
- 正常重力/碰撞；
- 规则方块世界；
- 可选中、破坏、放置方块；
- 明确的 Minecraft Classic 视觉语言；
- 完整 VGA 画面；
- 连续运行无 GPU fault；
- ring head/tail 稳定追平；
- 物理板验证记录和对应的全部 artifact SHA-256。

---

## 22. 安全说明

- 本工程所有现有操作都是易失 JTAG 操作。
- 不写 TF 卡。
- 不写 FPGA 配置 Flash。
- 不执行 `.jic/.pof` 持久化编程。
- 不在仓库保存密码。
- 不把远程 Windows 磁盘或板上 TF 当作可随意覆盖的构建目标。
- 删除或覆盖生成目录前先确认绝对路径处于本工程内。
- 任何 PL 重配前必须停住 HPS 软件并验证 halt。

这份说明书描述的是 2026-07-26 当前磁盘源码、最新本地编译产物以及最后一次已知板卡
状态。若硬件已被用户重新上电或重新配置，接手 AI 必须先用只读 JTAG 检查重新建立事实，
不能假设板上状态仍与本文完全相同。
# 2026-07-27 GPU v2 接手必读

本段优先于下方所有旧架构说明。当前工程已经升级为 `VGX2 / ABI 2.0`：

- VGA 最终输出仍为原生 `640×480 RGB565`，没有降低显示分辨率。
- 片上工作块改为 `160×96`，一帧由 `4×5` 共 20 个 tile 拼接到 HPS DDR。
- 颜色和 Z16 各分成四个交织 M10K bank；三角形每组并行判断四个像素，清屏每拍写四个像素。
- tile flusher 每次并行读取四个像素，两组组成一个 128-bit F2SDRAM 写拍。
- 保留 `CLEAR(0x03)`、`TRIANGLE(0x20)`、`FLUSH(0x30)`，新增
  `RECT(0x21)`、`COLUMN(0x22)`、`SPAN(0x23)`，用于降低 Doom 墙列、平面跨度和 HUD 的软件命令复杂度。
- 顶层已经完全删除 PS/2 和拨码开关输入，只保留 DE1-SoC 的四个 `KEY`：
  KEY0 前进、KEY1 后退、KEY2 左转、KEY3 右转、KEY0+KEY1 开火、KEY2+KEY3 使用。
- 当前硬件 ID 为 `0x56475832`，ABI 为 `0x00020000`，tile geometry CSR 为
  `0x006000A0`。完整寄存器与命令格式以 `docs/GPU_ABI.md` 为准。
- 最新综合资源：2780 ALM、68 M10K、507904 block-memory bits、10 DSP；
  相比 v1 的 308 M10K，片上 RAM 占用显著下降。
- 最新生产 SOF SHA-256：
  `91400BB264331E99BE7672582D03AAAD70C7F285E23FD83B98D8F93B91314D0D`。
- Stage1 修复了 16.16 深度字为有符号数的远平面问题；所有深度整数部分均限制在
  `0x0000..0x7FFE`，避免远景被误判为负深度并遮挡整个场景。

五组 RTL 仿真、按键/组合键自测、640×480 主机参考渲染以及 Quartus 完整综合和时序
均已通过。100 MHz HPS 用户时钟在慢角 85°C 的 setup slack 为 `+0.424 ns`，
慢角 0°C 为 `+0.483 ns`。任何再次下载 SOF 的操作仍必须先执行
`scripts/halt_and_verify_hps.ps1`，只有取得新鲜的 `HPS_HALT_VERIFIED` 证据后才能执行
`scripts/program_sof_and_run_stage0.ps1`。
