# 关键产物与 SHA-256

校验日期：2026-07-31

## 1. DE1-SoC GPU

| 文件 | 字节数 | SHA-256 |
|---|---:|---|
| `E:\FPGA_Projects\de1soc_game_console\hardware\gpu_quartus\output_files\gpu_bridge_gate.sof` | 7,346,680 | `489D407848C0D8B134EFDA626548AF8F0687175FEC40CA3885D99D3A702F1DFE` |

保存点：

`E:\FPGA_Projects\de1soc_game_console\checkpoints\20260730_gpu_reuse_handoff_v1`

该保存点自带 `SHA256SUMS.txt`，应以它验证保存点内部文件。

## 2. DE1-SoC 高吞吐 NPU

| 文件 | 字节数 | SHA-256 |
|---|---:|---|
| `E:\FPGA_Projects\de1soc_yolov5_npu\hardware\quartus\output_files\yolov5_npu.sof` | 7,338,180 | `53A3BE9DF950B45AED3119CC1185C48925AE98154A0FE86ADF0588BD3D67C474` |

配套软件哈希见：

`E:\FPGA_Projects\de1soc_yolov5_npu\docs\hardware-test-report.md`

硬件验收标记：

`NPU_HARDWARE_SELFTEST_PASS`

## 3. DE1-SoC YOLOv5 + VGA

| 文件 | 字节数 | SHA-256 |
|---|---:|---|
| `E:\FPGA_Projects\de1soc_yolov5_display\hardware\quartus\output_files\yolov5_display.sof` | 7,357,895 | `FAE9AD4BF7A8911FF6C0FD64C4BE023B72987E4108ACD1892E0D9EEF8E1EBE9F` |

完整交接包：

`E:\FPGA_Projects\de1soc_yolov5_display\checkpoints\de1soc_yolov5_display_vga25_user1cnt9_20260730.zip`

交接包 SHA-256：

`D8636CDA36D62C39D66777E8AC9B5524CA339750C0DCD44997FAD169DD86B99F`

详细的 DDR init、runtime、model 和测试图片哈希见
`docs\CHECKPOINT_20260730.md`。

## 4. XC7K480T Qwen2.5-1.5B

| 文件 | 字节数 | SHA-256 |
|---|---:|---|
| `E:\a\q24_banked4\output\design_1_wrapper_qwen2g_q14_10_score22_banked4_c0.bit` | 18,735,118 | `4F2EFB6D58D9E58E24BA0A0282144799F667F86C9148A1C67D99D28D242D90ED` |
| `C:\Users\minga\Desktop\vps\fpga_accel\08_full_fpga\output\qwen2g_generate_q14_10_score22_banked4.zip` | 2,148,344 | `306B578043B8BC2DF96479C48F2F3FA6A0AB90CD7D811168635FAA6730E845A2` |
| `E:\accelerator\qwen2g\quantized\model.bin` | 1,547,047,424 | `ADE906FE0D2430037AE24482BA00A589873580D5FFBB4D173FF55E1A546F3440` |
| `E:\accelerator\qwen2g\quantized\metadata_q14_10_score22.bin` | 16,777,216 | `58E2EC1C80DCB51C745BDA0A79BBE1495C60A0A51A1A1F878EBEF0408D2969C8` |

上述四项以及远程主机程序必须配套。旧 metadata 不得与 banked4 Q14.10
bitstream 混用。

## 5. 校验命令

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath '<文件绝对路径>'
```

计算所得 SHA-256 必须逐字符一致。文件名相同而哈希不同，应当视为另一个
构建版本。

