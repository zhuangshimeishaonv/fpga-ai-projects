# DE1-SoC YOLOv5 FPGA NPU + VGA 工程架构

## 1. 文档状态

- 工程目录：`E:\FPGA_Projects\de1soc_yolov5_display`
- 硬件平台：Terasic DE1-SoC，Cyclone V SoC `5CSEMA5F31C6`
- Quartus：Prime Lite 25.1
- 模型：YOLOv5 v7.0 `yolov5n`
- 模型输入：`1 x 3 x 160 x 160`，INT8
- 显示输出：640x480 RGB565 VGA，25 MHz 像素时钟，约 59.52 Hz
- 启动方式：USB-Blaster JTAG 易失加载
- 外部存储策略：不使用 SD/MMC，不写入 QSPI/Flash
- 已验证版本日期：2026-07-30

本文描述的是已在物理板卡上通过推理和 VGA 回读验证的版本，而不是目标
规划或未实现功能。

## 2. 顶层结构

```mermaid
flowchart LR
    HOST["本机 E: 工程<br/>模型编译/Quartus/测试图"]
    REMOTE["远程 Windows 主机<br/>USB-Blaster 服务"]
    JTAG["USB-Blaster JTAG"]
    ARM["HPS Cortex-A9<br/>调度/预处理/后处理"]
    DDR["HPS DDR3<br/>模型/张量/帧缓冲"]
    NPU["FPGA INT8 NPU<br/>30 MAC/cycle"]
    GPU["复用 GPU 扫描输出<br/>DDR RGB565 读取"]
    VGA["ADV7123 + VGA<br/>640x480"]

    HOST -->|"SSH/SCP"| REMOTE
    REMOTE --> JTAG
    JTAG -->|"SOF + OCRAM 程序 + DDR 数据"| ARM
    ARM <-->|"LWH2F CSR"| NPU
    ARM --> DDR
    NPU <-->|"128-bit F2SDRAM"| DDR
    GPU <-->|"128-bit F2SDRAM"| DDR
    ARM -->|"绘制检测框/标签"| DDR
    GPU --> VGA
```

系统采用 ARM 控制、FPGA 加速的异构结构。它不是一个完全由 FPGA 独立运行
全部 YOLO 图的 NPU：

- FPGA NPU 执行量化卷积核心。
- ARM 负责图层调度、im2col、Add、Concat、Resize、MaxPool、YOLO 解码、
  NMS 和检测框/标签绘制。
- 复用 GPU 仅负责从 DDR 持续读取 RGB565 帧缓冲并生成 VGA 时序；本工程
  的检测界面不依赖原游戏工程的其它功能。

## 3. 时钟与复位

| 时钟域 | 来源 | 频率 | 使用者 |
|---|---|---:|---|
| NPU/桥接 | HPS `h2f_user0_clk` | 80 MHz | NPU、LWH2F、F2SDRAM 侧 |
| GPU/VGA | HPS `h2f_user1_clk` | 100 MHz | GPU、DDR 扫描输出 |
| VGA 像素 | GPU 内部 user1 四分频 | 25 MHz | ADV7123、VGA 输出 |

VGA 参数：

| 项目 | 数值 |
|---|---:|
| 可见区 | 640 x 480 |
| 水平总计 | 800 |
| 垂直总计 | 525 |
| 水平同步区 | 656..751，低有效 |
| 垂直同步区 | 490..491，低有效 |
| 帧率 | `25 MHz / (800 x 525) = 59.52 Hz` |

重要约束：Quartus/Platform Designer 中显示 100 MHz 并不能证明板上 HPS
实际输出了 100 MHz。Cyclone V HPS 外设 PLL 为 1 GHz，
`S2FUSER1CLK_CNT` 必须为 9：

```text
1000 MHz / (9 + 1) = 100 MHz
100 MHz / 4 = 25 MHz VGA_CLK
```

错误值 511 会产生约 1.953 MHz user1 和约 0.488 MHz VGA_CLK，表现为
显示器“无视频输入”。`scripts/generate_ddr_init_handoff.ps1` 已加入严格
门禁，要求最终 QTS 头文件中的计数器为 9。

## 4. Platform Designer 互连

Platform Designer 系统位于：

`hardware/system/yolov5_display_system.qsys`

主要组件和互连：

- Cyclone V HPS
- `yolov5_dma_engine` 自定义 NPU
- `voxel_gpu_shell` 复用 GPU 包装层
- HPS Lightweight H2F Avalon-MM：ARM 访问 GPU/NPU CSR
- 128-bit FPGA-to-SDRAM Avalon-MM：NPU 和 GPU 访问 HPS DDR3
- user0 与 user1 间由 Platform Designer 生成时钟跨域适配器

双时钟互连会生成较深的响应 FIFO。本工程对特定生成 FIFO加入确定性
`MLAB` 映射补丁，以避免超过 Cyclone V 的 M10K 数量。补丁由
`scripts/regen_yolov5_display_system.ps1` 精确匹配并校验；重新生成 Qsys
后必须运行完整 Quartus 编译，不能跳过内容门禁。

## 5. FPGA NPU

RTL：

- `hardware/ip/yolov5_dma_engine/yolov5_dma_engine.sv`
- `hardware/ip/yolov5_dma_engine/yolov5_dma_engine_hw.tcl`

实现参数：

| 项目 | 数值 |
|---|---:|
| 输出通道并行度 | 10 |
| 每输出通道 INT8 MAC lane | 3 |
| 峰值 MAC/cycle | 30 |
| 最大 K group | 768 |
| DDR 数据宽度 | 128 bit |
| 权重/激活 | 有符号 INT8 |
| 累加器 | 32 bit |
| 量化 | 每通道 bias、multiplier、shift、zero point |
| 激活 | 256 项 LUT |

引擎 ID 为 `0x4E504431`（`NPD1`），能力寄存器为 `0x030A0A1E`。

NPU 对每个卷积作业执行：

1. ARM 在 DDR 中建立 im2col 行。
2. ARM 写入权重、bias、量化系数和激活 LUT。
3. ARM配置输入/输出地址、K group、像素数和有效输出通道。
4. NPU 以 128-bit beat 从 DDR 取输入。
5. 10 个输出通道各执行 3 路 INT8 点积并累加。
6. NPU 完成 per-channel requantization/activation，并写回 DDR。
7. ARM 轮询状态并调度下一作业。

## 6. ARM 裸机运行时

运行时：

- `software/runtime/start.S`
- `software/runtime/runtime.c`
- `software/runtime/runtime.ld`
- `software/runtime/model_generated.h`

运行地址为 `0x06800000`，栈顶为 `0x06F00000`。当前运行时不依赖 Linux
或 SD 卡文件系统，由 JTAG 直接装入 DDR 后启动。

模型图共 85 个操作：

| 操作 | 数量 | 执行位置 |
|---|---:|---|
| Conv | 60 | FPGA NPU |
| Add | 7 | ARM |
| Concat | 13 | ARM |
| Resize | 2 | ARM |
| MaxPool | 3 | ARM |

运行时最后完成三个 Detect 输出的解码与 NMS，把输入图、检测框和标签写到
`0x20000000` 的 640x480 RGB565 帧缓冲，然后使能 GPU 扫描输出。

## 7. 地址规划

| 地址 | 用途 |
|---:|---|
| `0xFF200000` | GPU LWH2F CSR |
| `0xFF240000` | NPU LWH2F CSR |
| `0xFFFF0000` | JTAG DDR 初始化器的 OCRAM 装载地址 |
| `0x06800000` | ARM 推理运行时 |
| `0x06F00000` | ARM 运行时栈顶 |
| `0x08000000` | INT8 张量 arena 起点 |
| `0x0A000000` | im2col 工作区 |
| `0x0E000000` | NPU 临时输出区 |
| `0x10000000` | 编译后的模型包 |
| `0x20000000` | 640x480 RGB565 前帧缓冲 |
| `0x03FEB000` | JTAG/ARM 诊断 mailbox |

模型包当前大小为 2,607,103 字节，张量 arena 为 1,333,952 字节。模型包
开头 76,800 字节是 `1 x 3 x 160 x 160` INT8 输入，偏移 76,800 开始是
614,400 字节的 RGB565 显示底图，后续为权重和量化参数。

## 8. GPU 与 VGA 数据流

复用模块：

- `hardware/rtl/voxel_gpu_shell.sv`
- `hardware/rtl/voxel_vga_scanout.sv`
- 以及其依赖的原 GPU RTL

显示路径：

```mermaid
sequenceDiagram
    participant ARM
    participant DDR
    participant GPU
    participant DAC as ADV7123/VGA

    ARM->>DDR: 写入 640x480 RGB565 图像
    ARM->>DDR: 绘制检测框和标签
    ARM->>GPU: 设置 front_buffer=0x20000000 并使能
    loop 每帧
        GPU->>DDR: 128-bit burst 预取
        DDR-->>GPU: RGB565 像素
        GPU->>DAC: RGB888 + HS/VS/BLANK + 25 MHz CLK
    end
```

GPU 硬件 ID 为 `0x56475833`（`VGX3`）。硬件验收要求：

- GPU ID 正确
- fault code 为 0
- front buffer 为 `0x20000000`
- frame counter 非零并按约 59.52 Hz 增长

## 9. 模型编译与测试图

模型来源：

- `models/yolov5n.pt`
- `models/yolov5n.onnx`

编译器：

- `tools/compile_yolov5n_int8.py`
- `tools/validate_int8_model.py`

测试图打包工具：

- `tools/prepare_test_image_package.py`
- `scripts/prepare_generated_test_models.ps1`

测试图工具不会重新量化权重，只会在已有模型包副本中替换：

- 160x160 INT8 网络输入
- 640x480 RGB565 显示底图

生成的三张测试图位于 `assets/generated_tests`，板上回读结果位于
`artifacts/generated_test_results`。物理板实测检测数分别为：

| 场景 | 检测数 | NPU error | GPU fault |
|---|---:|---:|---:|
| 城市公交/车辆/行人 | 6 | 0 | 0 |
| 室内人物/狗/椅子 | 3 | 0 | 0 |
| 公园多人/自行车/物品 | 7 | 0 | 0 |

## 10. 纯 JTAG 启动流程

```mermaid
flowchart TD
    A["Quartus Programmer 写入 SOF"] --> B["BootROM warm reset/halt"]
    B --> C["DDR init 装入 OCRAM 0xFFFF0000"]
    C --> D["配置 PLL/IOCSR/Pinmux"]
    D --> E["DDR3 校准并释放 FPGA bridge"]
    E --> F["模型包写入 DDR 0x10000000"]
    F --> G["ARM runtime 写入 0x06800000"]
    G --> H["ARM 调度 FPGA NPU 推理"]
    H --> I["ARM 解码/NMS/绘制"]
    I --> J["GPU 持续输出 VGA"]
    J --> K["JTAG 回读帧缓冲作为证据"]
```

完整部署脚本：

```powershell
& E:\FPGA_Projects\de1soc_yolov5_display\scripts\remote_deploy_and_run.ps1
```

生成图片三轮硬件测试：

```powershell
& E:\FPGA_Projects\de1soc_yolov5_display\scripts\prepare_generated_test_models.ps1
& E:\FPGA_Projects\de1soc_yolov5_display\scripts\deploy_generated_test_models.ps1
```

通过标志：

```text
DDR_INIT_S2FUSER1_100MHZ_GATE_PASS
JTAG_ONLY_DDR_INIT_PASS
YOLOV5_MODEL_LOAD_VERIFY_PASS
YOLOV5_RUNTIME_LOAD_VERIFY_PASS
YOLOV5_FPGA_INFERENCE_DISPLAY_PASS
REMOTE_YOLOV5_DEPLOYMENT_PASS
ALL_GENERATED_IMAGE_HARDWARE_TESTS_PASS
```

## 11. 综合资源与时序

| 资源 | 使用 | 可用 | 占用 |
|---|---:|---:|---:|
| ALM | 21,183 | 32,070 | 66% |
| 寄存器 | 19,267 | - | - |
| Block memory bits | 2,856,160 | 4,065,280 | 70% |
| RAM blocks | 382 | 397 | 96% |
| DSP | 71 | 87 | 82% |

所有已命名关键时钟在所有分析 corner 上均为正裕量：

- 最差 setup：`+0.815 ns`
- 最差 hold：`+0.034 ns`
- VGA 像素时钟约束：`40.000 ns`

RAM block 已达到 96%，是后续扩展 NPU 时最紧张的资源。任何增加片上
buffer 的改动都必须重新检查 M10K/MLAB 映射。

## 12. 当前制品身份

```text
FAE9AD4BF7A8911FF6C0FD64C4BE023B72987E4108ACD1892E0D9EEF8E1EBE9F  yolov5_display.sof
683B786715277616029D292569AEF518F004B1FCBEBF2545D106DF2ABF9863BA  ddr_init.bin
AE79CF23243C6717F90EDD3D6FFADB29D85868BB1CAAC14627948334B751A0B1  runtime.bin
9C41C138927806D87286C24DDCD132A3DEA5940702411BB8BBE1240D81BEBD70  yolov5n_int8.bin
```

其中 DDR 初始化器哈希 `683B...63BA` 是包含 user1 分频计数器 9 的版本。
旧哈希 `9573...61AF` 不应再用于 VGA 双时钟版本。

## 13. 修改规则与已知限制

- 不修改早期游戏机工程；这里只复用其 GPU RTL。
- 不使用 SD 卡或 Flash，掉电后必须重新 JTAG 部署。
- 不能只看帧缓冲内容判断 VGA 正常；还必须检查 HPS PLL handoff 和 GPU
  frame counter。
- 当前输入为 160x160，放大到 VGA 后会出现像素感；这是模型输入分辨率，
  不是 VGA 时序故障。
- 当前标签缓冲和字体较简单，目标密集时标签可能重叠。
- 非 `PERSON`、`BUS` 类别在当前精简字体/类别显示路径中可能显示为
  `OBJECT`，不代表 NPU 没有检测框。
- 当前 ARM cache 策略偏保守，性能仍有提升空间。

任何架构性修改完成后，至少重新执行：

1. Platform Designer 内容门禁
2. NPU RTL 自测
3. VGA 25 MHz RTL 时钟自测
4. Quartus 全编译与全 corner STA
5. JTAG DDR 初始化
6. 一次完整 FPGA 推理与帧缓冲回读

