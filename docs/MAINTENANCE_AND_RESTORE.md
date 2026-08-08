# 维护、备份与恢复规则

## 1. 当前整理原则

- 不移动 Quartus/Vivado 工程目录，避免破坏绝对路径、Qsys/IP cache 和
  block design 引用。
- 不删除历史分支；只在总索引中标记“正式”“基线”“实验”。
- 源码、生成数据库、发布产物、实测日志和模型资产分开描述。
- “综合通过”“板上链路通过”“算法结果正确”分别验收。

## 2. 建议备份集合

### DE1-SoC GPU

至少备份：

- `E:\FPGA_Projects\de1soc_game_console`
- `checkpoints\20260730_gpu_reuse_handoff_v1`
- 对应 checkpoint ZIP

### DE1-SoC NPU

至少备份：

- `E:\FPGA_Projects\de1soc_yolov5_npu`
- `E:\FPGA_Projects\de1soc_yolov5_display`
- `de1soc_yolov5_display` 的 checkpoint ZIP

早期 `de1soc_yolo_npu_verified` 可作为历史基线单独归档，但不应覆盖
高吞吐 NPU。

### XC7K480T 1.5B

必须一起备份：

- `C:\Users\minga\Desktop\vps\fpga_accel`
- `E:\accelerator\qwen2g`
- `E:\accelerator\project_1`
- `E:\a\q24_banked4`
- 板卡文件仓库

模型本体约 1.55 GB，备份后必须记录 SHA-256。不要只保存 `.xpr`：
该工程引用外部 XDC、HLS IP、模型文件和主机端程序。

## 3. 修改后的验收顺序

### Quartus / DE1-SoC

1. Platform Designer 重新生成成功。
2. Quartus 全编译成功。
3. 所有相关时钟域 setup/hold 通过。
4. 核对资源和器件/板卡 revision。
5. 只写 volatile FPGA SRAM。
6. ARM 自检或端到端硬件回归通过。
7. 更新 SOF、软件、模型和 checkpoint 的 SHA-256。

### Vivado / XC7K480T

1. HLS C simulation 和综合通过。
2. 导出 IP 的 VLNV、接口和 SHA-256 已记录。
3. Vivado block design validate 成功。
4. route status 为 fully routed，0 routing error。
5. WNS/WHS 非负，TNS/THS 为 0。
6. 检查 DRC、clock interaction 和 unconstrained I/O。
7. Windows XDMA、MIG C0、模型加载和命令完成通过。
8. 逐层与 CPU 定点参考对齐后，才能标记模型数值验收。

## 4. 文档更新规则

任何正式版本变化至少更新：

- 工程内部 `README` 或 `CURRENT_STATE.md`
- 本总索引的 `PROJECT_MAP.md`
- `ARTIFACT_MANIFEST.md`
- 构建日期、工具版本、器件完整料号
- 资源、时序、通过标记和已知限制

不要用“运行了”“PASS”笼统代替验证范围。必须写清楚通过的是仿真、
实现、接口链路、计算核还是完整算法。

