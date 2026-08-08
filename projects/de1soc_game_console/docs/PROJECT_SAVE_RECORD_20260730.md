# DE1-SoC 游戏机工程保存记录

保存时间：2026-07-30 09:40 +08:00  
工程根目录：`E:\FPGA_Projects\de1soc_game_console`  
检查点：`checkpoints\20260730_gpu_reuse_handoff_v1`  
归档包：`checkpoints\20260730_gpu_reuse_handoff_v1.zip`

## 1. 保存目的

本检查点用于：

1. 保留当前已经通过实板回归的 DE1-SoC GPU 和游戏机系统；
2. 让后续 AI 在不依赖旧 Linux、旧 DoomGPU 或 TF 卡启动实验的情况下复用 GPU；
3. 能够从保存的 RTL、Qsys、约束、软件、素材和构建脚本重新生成产物；
4. 保留当前 SOF、裸机程序、Quartus 报告和实板验证证据，便于回退。

## 2. 当前有效架构

- 板卡：Terasic DE1-SoC
- FPGA：Cyclone V `5CSEMA5F31C6`
- Quartus：25.1std.0 Build 1129 Lite Edition
- 显示：640×480 RGB565 VGA 双缓冲
- GPU Tile：320×240，完整画面使用 2×2 Tile
- HPS：Cortex-A9 裸机运行时
- 程序加载：JTAG 初始化 Stage0，网口向 HPS DDR 发送裸机程序
- 当前不依赖 Linux，也不采用 TF 卡自主启动

## 3. 当前权威产物

| 产物 | 工程内位置 | SHA-256 |
|---|---|---|
| FPGA SOF | `hardware\gpu_quartus\output_files\gpu_bridge_gate.sof` | `489d407848c0d8b134efda626548af8f0687175fec40ca3885d99d3a702f1dfe` |
| 游戏机菜单 | `software\game_console\build\game_console.bin` | `151e23ff9df452bf0363ab1ab89667d1756ef9c70663f14bf6205e3161676cef` |
| GPU 3D 示例 | `software\stage1\build\stage1.bin` | `948513bc5ec96e499bfccb181996fa1e2bc3665d7f5acd96ee7d486ff84c7c82` |
| Doom 裸机程序 | `software\doom_baremetal\build\doom_baremetal.bin` | `b2489b1edbe679e41185cebe7b6037082dc23406c1c04bd558d5cf886e9788d8` |

归档生成后，应以检查点内 `SHA256SUMS.txt` 和 ZIP 旁的
`.zip.sha256` 为最终完整性依据。

## 4. 已验证状态

最后一次完整 DE1-SoC 实板回归结果：

```text
ALL_GAMES_REGRESSION_PASS games=10 menu=pass play=pass exit=pass gpu_faults=0
```

自该回归之后，RTL、Qsys、约束、SOF、Stage1、游戏菜单和 Doom 二进制均未
发生变化。2026-07-29 之后新增的是 GPU 复用交接文档，不需要为本次保存重新
综合或重新下载板卡。

## 5. Quartus 基线

Fitter 状态：成功。

| 资源 | 使用量 |
|---|---:|
| ALM | 9,085 / 32,070（28%） |
| Registers | 12,619 |
| Block memory bits | 2,671,840 / 4,065,280（66%） |
| RAM blocks | 352 / 397（89%） |
| DSP blocks | 59 / 87（68%） |

标准慢速模型主要时钟时序：

| 模型/时钟 | Setup slack | TNS |
|---|---:|---:|
| Slow 1100mV 85C / `h2f_user0_clk` | +1.025 ns | 0 |
| Slow 1100mV 0C / `h2f_user0_clk` | +0.914 ns | 0 |

当前 STA summary 中 setup、hold、recovery、removal 和 minimum pulse width
检查的 TNS 均为 0。检查点同时保存 `.fit.rpt`、`.sta.rpt`、summary 和已经
生成的完整路径报告；不需要为了保存动作重新运行 Quartus。

## 6. 检查点内容

检查点保存：

- 当前 GPU RTL、自定义 IP、Qsys、QPF/QSF、顶层和 SDC；
- RTL 自检仿真和仿真脚本；
- Stage0、Stage1、游戏菜单、Doom 及通用 USB 输入源码；
- 游戏菜单重建所需的生成素材；
- 当前构建、仿真、JTAG、网络加载和回归脚本；
- GPU ABI、USB HID、完整游戏回归与 GPU 复用文档；
- 当前 SOF、Stage0、网络加载器、Stage1、菜单和 Doom 二进制；
- Fitter、STA、Map 和全路径时序报告；
- 逐文件 SHA-256 清单。

以下内容有意不复制进检查点：

- Quartus `db`、`incremental_db` 等可重建数据库；
- `tmp` 和预览帧缓存；
- 历史检查点、历史 release 和失败的 TF 启动镜像；
- 大型官方 U-Boot 源码镜像；
- 旧 Linux/DoomGPU 工程。

## 7. 恢复顺序

1. 解压 `20260730_gpu_reuse_handoff_v1.zip`。
2. 先读根目录 `GPU_REUSE_AI_HANDOFF.md`。
3. 用 `SHA256SUMS.txt` 校验解压后的全部文件。
4. 将 `source` 内的相对目录覆盖或复制到新的工程根目录。
5. 使用 Quartus 25.1 Lite 打开
   `hardware\gpu_quartus\gpu_bridge_gate.qpf`。
6. 若只开发游戏，优先复用 `software\stage1` 的 GPU 命令环，不改 RTL。
7. 若修改 RTL，先运行六组 RTL 自检，再生成 Qsys、完整编译并检查完整 STA。
8. 下载 SOF 前核对目标器件、JTAG 链和 SOF SHA-256。

## 8. 权威性说明

后续 AI 应以以下文件为入口：

```text
GPU_REUSE_AI_HANDOFF.md
docs\PROJECT_SAVE_RECORD_20260730.md
source\hardware\gpu_system\gpu_system.qsys
source\hardware\rtl\
source\software\stage1\stage1.c
```

`AI_HANDOFF_MANUAL.md`、旧 TF 启动文档和旧 DoomGPU/Linux 资料只保留历史
意义，不得覆盖本检查点中记录的当前架构、Tile 尺寸、ABI 或部署方式。
