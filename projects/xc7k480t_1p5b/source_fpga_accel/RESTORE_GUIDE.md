# 工程恢复与重建指南

记录日期：2026-07-30

## 1. 版本配套关系

当前比特流必须与以下文件配套：

- 比特流：`design_1_wrapper_qwen2g_q14_10_score22_banked4_c0.bit`
- 模型：`model.bin`
- 元数据：`metadata_q14_10_score22.bin`
- 远程程序：`C:\Xilinx\XDMA\qwen_runtime`

旧版 metadata 的定点格式和内存布局可能不同，不可混用。归档中的 SHA256 是判断文件是否匹配的最终依据。

## 2. 关键位置

| 内容 | 位置 |
|---|---|
| 本机工程 | `C:\Users\minga\Desktop\vps\fpga_accel` |
| Vivado 基础工程 | `E:\accelerator\project_1` |
| 当前 Vivado 实现 | `E:\a\q24_banked4` |
| 量化模型 | `E:\accelerator\qwen2g\quantized` |
| 板卡文件 | `E:\BaiduNetdiskDownload\LC480T\vivado 板卡文件\ypcb_00338_1p1_hack-main\ypcb003381p1` |
| 远程 XDMA 目录 | `C:\Xilinx\XDMA` |
| 远程运行目录 | `C:\Xilinx\XDMA\qwen_runtime` |

## 3. 恢复现有硬件运行

1. 用户在 Vivado Hardware Manager 中手动下载当前比特流。
2. 用户自行执行不断电软重启，使 PCIe 重新枚举。
3. 确认设备管理器中的 Xilinx XDMA 设备无错误。
4. 用 `xdma_info.exe` 确认 H2C/C2H 通道。
5. 确认 MIG C0 校准成功。
6. 运行远程加载脚本，把 metadata 和 model 写入 DDR。
7. 先用短输出做 smoke test，再打开本机 GUI。

自动化脚本不得自行下载比特流或重启远程电脑。该操作由用户明确执行并确认。

本机查看远程设备状态：

```powershell
python C:\Users\minga\Desktop\vps\fpga_accel\10_full_runtime\remote_chat.py info
```

远程加载模型：

```bat
C:\Xilinx\XDMA\qwen_runtime\load_remote_model.bat
```

启动本机 GUI：

```powershell
python C:\Users\minga\Desktop\vps\fpga_accel\10_full_runtime\remote_gui.py
```

## 4. 重编译远程 C 程序

远程主机已经安装 MSVC Build Tools。应在 Visual Studio x64 Native Tools 环境中编译：

```bat
cd /d C:\Xilinx\XDMA\qwen_runtime
build.bat
```

预期产物是同目录下的用户态 `.exe`。程序只依赖 Windows SetupAPI 和标准文件 I/O，不应链接驱动侧 `xdma.lib`。

## 5. 重建 HLS IP

工具版本：Vitis HLS 2022.2。

核心源文件：

```text
08_full_fpga\src\qwen2g_decode.cpp
```

从 Vitis HLS 2022.2 命令行运行以下 Tcl。它会创建 solution、执行综合并导出 Vivado IP：

```bat
cd /d C:\Users\minga\Desktop\vps\fpga_accel\08_full_fpga
vitis_hls -f build_qwen2g_q14_10_score22_banked4.tcl
```

预期产物：

```text
08_full_fpga\output\qwen2g_generate_q14_10_score22_banked4.zip
```

导出后先核对 SHA256；修改过源码时必须重新做 C simulation、C synthesis，必要时做 C/RTL co-simulation。

## 6. 重建 Vivado 比特流

工具版本：Vivado 2022.2。当前实现以 `E:\accelerator\project_1` 为基础，将导出的 HLS IP 接入 XDMA、MIG 和 AXI 网络。

从 Vivado 2022.2 Tcl Shell 依次运行综合和实现脚本：

```bat
cd /d C:\Users\minga\Desktop\vps\fpga_accel\03_vivado
vivado -mode batch -source build_qwen2g_q14_10_score22_banked4_c0_synth.tcl
vivado -mode batch -source build_qwen2g_q14_10_score22_banked4_c0_bitstream.tcl
```

构建目录使用：

```text
E:\a\q24_banked4
```

预期产物：

```text
E:\a\q24_banked4\output\design_1_wrapper_qwen2g_q14_10_score22_banked4_c0.bit
```

生成比特流前必须满足：

- `report_timing_summary` 中 WNS >= 0。
- TNS = 0。
- 没有 setup/hold violation。
- DRC 没有阻止写 bitstream 的错误。
- XDMA 链路宽度、BAR、AXI 地址和主机程序一致。
- MIG C0 的时钟、复位和校准状态保持一致。

## 7. 校验归档

在归档目录执行：

```powershell
Get-Content .\checksums.sha256
Get-FileHash .\artifacts\* -Algorithm SHA256
Get-FileHash .\source_snapshot_2026-07-30.zip -Algorithm SHA256
```

模型本体不在归档中重复保存。恢复前对 `model.bin` 重新计算 SHA256，并与 `CURRENT_STATE.md` 和 `external_assets.txt` 比较。

