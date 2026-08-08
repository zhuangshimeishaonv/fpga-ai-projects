# 统一工程副本布局

整理日期：2026-07-31

本目录包含工程本体的归档副本。所有原始目录仍保留在原路径；副本用于统一
浏览、备份和交接，不自动替换原工程。

## DE1-SoC

| 副本 | 原始正式工程 | 复制范围 |
|---|---|---|
| `de1soc_game_console` | `E:\FPGA_Projects\de1soc_game_console` | 完整复制，包括源码、硬件、软件、报告、checkpoint 和 release |
| `de1soc_yolov5_npu` | `E:\FPGA_Projects\de1soc_yolov5_npu` | 完整复制，包括 RTL、Quartus、ARM 自检、报告和 bitstream |
| `de1soc_yolov5_display` | `E:\FPGA_Projects\de1soc_yolov5_display` | 复制工程源码、硬件、软件、模型、测试产物和 checkpoint |
| `de1soc_yolo_npu_verified_baseline` | `E:\FPGA_Projects\de1soc_yolo_npu_verified` | 早期 8-lane NPU 基线，作为历史对照 |
| `legacy_de1soc_baremetal_voxel_gpu` | `C:\Users\minga\Desktop\vps\de1soc_baremetal_voxel_gpu` | 已从 C 盘删除的旧 GPU 工程副本 |
| `legacy_de1soc_doom_soc` | `C:\Users\minga\Desktop\vps\de1soc_doom_soc` | 已从 C 盘删除的旧 DE1-SoC Doom 工程副本 |
| `legacy_de1soc_minimal_doom` | `C:\Users\minga\Desktop\vps\de1soc_minimal_doom` | 已从 C 盘删除的旧最小 Doom 工程副本 |

YOLOv5 显示工程中的 `tools` 被排除，因为它是约 3.3 GB 的打包 Python
运行环境；实际工程脚本和工具说明仍然保留在 `scripts`、`tools` 之外的项目
目录中。需要完全复现时，使用原目录中的 `tools`，或按工程文档重新生成。

## XC7K480T 1.5B

`xc7k480t_1p5b` 下的四个目录共同组成一个可追溯归档：

| 副本目录 | 原始目录 | 用途 |
|---|---|---|
| `source_fpga_accel` | `C:\Users\minga\Desktop\vps\fpga_accel` | HLS、Vivado 脚本、主机程序、运行时和文档 |
| `model_qwen2g` | `E:\accelerator\qwen2g` | Qwen 模型、LoRA、量化模型、metadata 和 tokenizer |
| `vivado_base_project_1` | `E:\accelerator\project_1` | Vivado 基础 BD/PCIe/MIG 工程及实验脚本 |
| `vivado_final_q24_banked4` | `E:\a\q24_banked4` | 当前成功实现、报告和正式 bitstream |
| `vivado_historical_q24` | `E:\a\q24` | banked4 之前的历史实现和恢复尝试 |

模型目录排除了 `.venv`、`pip_cache`、`hf_cache` 和 `downloads`；这些是可再生
环境/缓存，不属于模型 ABI。`model`、`quantized`、`lora` 等实际模型资产已复制。

## 恢复注意事项

Vivado `.xpr` 和部分脚本含有原始绝对路径，因此副本是“完整工程归档”，不是
直接双击即可构建的重定位工程。要在新机器恢复 XC7K480T，先按
`E:\FPGA_Projects\FPGA_AI_PROJECTS_INDEX\docs\MAINTENANCE_AND_RESTORE.md`
把目录恢复到原始路径，再打开工程。

## 关键副本校验

副本中的正式 bitstream 和模型 SHA-256 与
`docs\ARTIFACT_MANIFEST.md` 一致。复制完成后已核验 GPU SOF、独立 NPU SOF、
YOLOv5 显示 SOF、XC7K480T bitstream、model.bin 和 Q14.10 metadata。
