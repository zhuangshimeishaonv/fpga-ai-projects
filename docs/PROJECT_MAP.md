# 工程谱系与正式版本

## 1. DE1-SoC GPU

正式工程：

`E:\FPGA_Projects\de1soc_game_console`

正式 revision：

`hardware\gpu_quartus\gpu_bridge_gate`

GPU 是一个面向 2D/voxel 游戏和轻量界面的固定功能渲染器，并不是
OpenGL/Vulkan 兼容的通用 GPU。它由 Cortex-A9 通过命令环调度，完成图元、
纹理、tile 渲染、DDR RGB565 framebuffer 和 VGA scanout。

权威资料：

- `GPU_REUSE_AI_HANDOFF.md`：复用接口和 ABI。
- `docs\GPU_ABI.md`：寄存器与命令格式。
- `docs\PROJECT_SAVE_RECORD_20260730.md`：保存点。
- `checkpoints\20260730_gpu_reuse_handoff_v1`：源码、报告和产物快照。

历史资料：

- `AI_HANDOFF_MANUAL.md` 是较早的交接记录。
- `software\tf_boot`、`software\tf_flasher` 等属于早期启动介质实验，
  不是复用 GPU 所必需的部分。

## 2. DE1-SoC NPU 工程族

### 2.1 早期基线

`E:\FPGA_Projects\de1soc_yolo_npu_verified`

该工程是 8-lane INT8 点积核，具有 64-byte activation/weight buffer 和
8 个 DSP。它证明了 HPS 轻量桥、命令寄存器和 ARM 自检链路，保留作历史
基线，不再作为性能开发入口。

### 2.2 高吞吐独立 NPU

`E:\FPGA_Projects\de1soc_yolov5_npu`

这是独立 NPU 的正式版本：

- 29 个输出通道并行。
- 每通道 9 个输入 lane。
- 合计 261 INT8 MAC/cycle。
- 87 条 DSP 双乘路径和 87 个 ALM 乘法器。
- 100 MHz 下峰值 26.1 GMAC/s，或按乘加两次操作计 52.2 GOPS。

它已经完成 RTL 仿真、Quartus 实现和 ARM-to-FPGA 板上自检，但尚无
HPS-DDR DMA、3×3 流窗口、双缓冲、完整 requant/activation 和 YOLO 层调度。
因此它是高性能计算 tile，不应写成“完整 YOLOv5 已运行”。

### 2.3 YOLOv5 + VGA 集成版

`E:\FPGA_Projects\de1soc_yolov5_display`

这是当前端到端演示工程。为给 DMA、DDR 桥、GPU/VGA 和控制逻辑留资源，
集成 NPU 使用 10 output channels × 3 lanes，即 30 MAC/cycle，低于独立
NPU 的 261 MAC/cycle。

ARM 负责 im2col、非卷积算子、YOLO decode/NMS 和 overlay；FPGA NPU
负责卷积；复用 GPU 只负责 DDR RGB565 scanout 和 VGA 输出。

这个项目与独立 NPU 是“完整度优先”和“峰值算力优先”两个不同分支，
不能用一个工程的资源或寄存器数据描述另一个工程。

## 3. XC7K480T 1.5B 工程

### 3.1 正式源代码

`C:\Users\minga\Desktop\vps\fpga_accel`

目录职责：

| 目录 | 内容 |
|---|---|
| `01_hls` | 已验收的 INT8 GEMV 基线 |
| `02_memory` | 早期 DDR 布局和加载镜像 |
| `03_vivado` | XDMA、MIG、BD 构建和实现脚本 |
| `04_host` | Windows XDMA GEMV 测试 |
| `05_runtime` | 小模型 NumPy 数值参考 |
| `06_hls_ops` | 分立 Transformer 定点算子 |
| `07_host_runtime` | 早期混合软硬件运行时 |
| `08_full_fpga` | 当前融合 Qwen HLS 引擎 |
| `09_large_model` | Qwen2.5-1.5B 模型量化和布局 |
| `10_full_runtime` | 当前 Windows XDMA + Python 运行时 |
| `11_archive` | 2026-07-30 源码归档 |

### 3.2 外部模型与工程

- `E:\accelerator\qwen2g`：模型、LoRA、量化文件和 tokenizer。
- `E:\accelerator\project_1`：Vivado 基础工程。
- `E:\accelerator\project_1_*`：复位、MIG、PCIe、Qwen 集成实验分支。
- `E:\a\q24`：早期 Q14.10 实现尝试。
- `E:\a\q24_banked4`：当前成功布线、时序通过并生成 bitstream 的正式实现。

### 3.3 当前准确结论

模型是 Qwen2.5-1.5B-Instruct，28 层、hidden 1536、FFN 8960、12 个 Q
head、2 个 KV head。权重为 INT8，激活为 24-bit Q14.10。

当前硬件能够完成模型加载、prefill、decode、argmax 和 token 回传，约
0.5 token/s；但 FPGA 第一个输出 token 已经与 CPU FP16 参考不同，因此
数值正确性尚未验收。正式表述应是：

> XC7K480T 上的完整 1.5B 硬件推理链路已经运行，当前仍在逐层数值对齐。

不能表述为“Qwen2.5-1.5B 已正确部署并可用”。

