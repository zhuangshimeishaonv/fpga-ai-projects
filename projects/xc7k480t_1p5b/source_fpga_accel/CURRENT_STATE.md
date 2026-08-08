# XC7K480T LLM 加速器当前状态

记录日期：2026-07-30

跨 GPU、NPU 和 LLM 工程的统一索引位于
`E:\FPGA_Projects\FPGA_AI_PROJECTS_INDEX\README.md`（整理日期 2026-07-31）。
本文件仍是 XC7K480T 工程状态的唯一权威入口。

本文是当前工程结论的唯一入口。旧报告中的 `PASS` 可能只表示硬件命令完成、输出格式合法，不等于模型数值与 CPU 参考实现一致。

## 1. 当前结论

已经完成：

- Windows 主机通过 XDMA 与 FPGA DDR 通信。
- 4 GiB 板载 DDR 的地址空间和双通道硬件连接已建立。
- 当前可用路径使用 DDR C0；C0 完成校准。
- Qwen2.5-1.5B-Instruct 的 INT8 权重和定点元数据可以装入板载 DDR。
- FPGA 能完成 Prefill、Decode 和 Argmax 控制流程，并返回合法 token ID。
- 当前最终实现通过时序：WNS `+0.005 ns`、TNS `0 ns`。
- 本机远程聊天脚本和 GUI 已具备输出上限、停止 token 和异常输出保护。

尚未完成：

- FPGA 输出尚未与 CPU FP16 参考结果数值对齐。
- DDR C1 当前未校准成功，实际运行只使用 C0。
- 当前速度约为 `0.5 token/s`，还没有进入性能优化阶段。
- 不能把当前工程描述为“已经正确部署可用的 Qwen 模型”；准确说法是“完整硬件推理链路已运行，数值仍在调试”。

## 2. 硬件与工具

| 项目 | 当前配置 |
|---|---|
| 板卡 | YPCB-00338-1P1 |
| FPGA | XC7K480T-2FFG1156 |
| PCIe | 板卡物理 x8，工程配置 Gen2 x4，XDMA |
| DDR | 2 x 2 GiB DDR3，共 4 GiB |
| 当前 DDR 状态 | C0 可用，C1 `calib=0` |
| 本机开发工具 | Vivado/Vitis HLS 2022.2 |
| 远程下载工具 | Vivado Lab 2024.2 |
| 远程 Windows 主机 | `192.168.1.143`，用户 `viva` |
| 远程运行目录 | `C:\Xilinx\XDMA\qwen_runtime` |

## 3. 模型与定点格式

- 模型：Qwen2.5-1.5B-Instruct
- 层数：28
- Hidden size：1536
- FFN size：8960
- Q heads：12
- KV heads：2
- Head dimension：128
- Vocabulary：151936
- Context：4096
- 权重：INT8
- 激活：24 位 Q14.10
- Attention score：22 位 Q8
- 采样：Argmax

外部大文件：

| 文件 | 大小 | SHA256 |
|---|---:|---|
| `E:\accelerator\qwen2g\quantized\model.bin` | 1,547,047,424 | `ADE906FE0D2430037AE24482BA00A589873580D5FFBB4D173FF55E1A546F3440` |
| `E:\accelerator\qwen2g\quantized\metadata_q14_10_score22.bin` | 16,777,216 | `58E2EC1C80DCB51C745BDA0A79BBE1495C60A0A51A1A1F878EBEF0408D2969C8` |

## 4. 当前硬件产物

最终比特流：

`E:\a\q24_banked4\output\design_1_wrapper_qwen2g_q14_10_score22_banked4_c0.bit`

SHA256：

`4F2EFB6D58D9E58E24BA0A0282144799F667F86C9148A1C67D99D28D242D90ED`

当前 HLS IP：

`08_full_fpga\output\qwen2g_generate_q14_10_score22_banked4.zip`

SHA256：

`306B578043B8BC2DF96479C48F2F3FA6A0AB90CD7D811168635FAA6730E845A2`

实现报告位于 `E:\a\q24_banked4\reports_impl`。最终时序为 WNS `+0.005 ns`、TNS `0 ns`，所有用户时序约束满足。

## 5. 整体实现原理

主机负责不适合固定硬件的数据准备和交互：

1. Python 完成聊天模板、tokenize 和 detokenize。
2. C 程序通过 XDMA H2C 把模型、元数据、prompt 写入 FPGA AXI 地址空间。
3. C 程序通过 AXI-Lite 写 HLS 控制寄存器，启动推理。
4. FPGA 从 DDR 读取权重、激活和 KV cache，逐层执行 Transformer。
5. FPGA 完成 Argmax，把 token ID 写入结果区。
6. 主机通过 XDMA C2H 读回 token，并显示进度和文本。

FPGA 内部主要数据通路：

```text
XDMA -> AXI Interconnect -> MIG DDR
                    |
                    +-> HLS Qwen accelerator
                         |- RMSNorm
                         |- Q/K/V projection
                         |- RoPE
                         |- Attention
                         |- Attention output projection
                         |- FFN gate/up/down projection
                         |- Residual
                         `- LM head + Argmax
```

QKV、Attention 输出和 FFN 三个投影都复用矩阵向量乘加结构。当前核心参数为：

- `K_LANES=16`：每拍并行处理 16 个乘法项。
- `M_LANES=4`：并行累加 4 个输出通道。
- `BATCH_TOKENS=8`：Prefill 按 8 个 token 分批。
- `LINEAR_TOKEN_LANES=4`：线性层并行处理 4 个 token 通道。

HLS C++ 描述循环、缓冲和接口；`PIPELINE`、`UNROLL`、`ARRAY_PARTITION`、接口 pragma 等约束决定生成的 RTL 并行度和存储结构。HLS 不是 CPU 上执行的 C 程序，而是把受约束的 C/C++ 调度成寄存器、DSP、BRAM、状态机和 AXI 接口。

## 6. DDR 地址布局

| 区域 | 起始地址 | 说明 |
|---|---:|---|
| Metadata | `0x00000000` | 16 MiB 定点参数和索引 |
| Model | `0x01000000` | INT8 权重，约至 `0x5D361200` |
| Key cache | `0x61000000` | Attention K cache |
| Value cache | `0x68000000` | Attention V cache |
| Activations | `0x70000000` | 中间激活与工作区 |
| Prompt | `0x79000000` | 输入 token |
| Result | `0x79010000` | 输出 token |
| HLS AXI-Lite | `0x100200000` | 控制和状态寄存器 |
| MIG status | `0x100300000` | DDR 校准状态 |

地址是 FPGA AXI 地址，不是 Windows 进程虚拟地址。XDMA 驱动把文件偏移转换为 AXI 事务。

## 7. 已确认的数值问题

测试提示词“你是谁”时，在相同聊天模板下：

- CPU FP16 前四个 token：`[40, 2776, 14589, 11]`，文本以 `I'm sorry,` 开头。
- FPGA 前四个 token：`[9707, 0, 2585, 646]`，文本以 `Hello! How can` 开头。

第一个 token 已经不同，因此问题发生在第一次完整前向计算之前，不是后续文本拼接问题。后续调试应逐层比较：

1. Embedding 输出。
2. 每层 RMSNorm 输出。
3. Q/K/V 投影。
4. RoPE 后的 Q/K。
5. Attention score、Softmax 和加权和。
6. FFN 三个投影。
7. 最终 Norm、LM head 和 Argmax。

每一层都应保存 CPU 定点参考值和 FPGA 中间值，定位第一个不一致元素。只有逐层误差满足预先定义的容差，才可以继续做吞吐优化。

## 8. 当前性能

一次 30-token prompt 加 4-token 输出约耗时 14.328 秒：

- Prefill：约 8 至 9 秒。
- Decode：约 1 至 2 秒/token。
- 总体：约 `0.5 token/s`。

当前首要任务是数值正确性。提高并行度、流水化、权重布局和 PCIe 传输效率应放在数值对齐之后。

## 9. 关键源码

- HLS 顶层：`08_full_fpga\src\qwen2g_decode.cpp`
- HLS 测试：`08_full_fpga\tb`
- 主机运行程序：`10_full_runtime\qwen_fpga.c`
- 本机远程命令行：`10_full_runtime\remote_chat.py`
- 本机 GUI：`10_full_runtime\remote_gui.py`
- Vivado 集成 Tcl：`08_full_fpga`
- 模型转换与量化：`09_large_model`

## 10. 下一阶段学习与开发顺序

1. 建立 CPU 定点逐层参考实现。
2. 给 HLS 增加可选的中间张量调试导出。
3. 用单层、单 token、小尺寸向量做 C simulation 和 C/RTL co-simulation。
4. 在真实板卡上逐检查点比较，找到首个分叉。
5. 修复数值并做多提示词回归。
6. 再分析 HLS latency、II、DSP 利用率和 DDR 带宽，决定并行度优化。
