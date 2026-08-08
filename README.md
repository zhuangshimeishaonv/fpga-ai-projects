# FPGA AI Projects

面向 FPGA GPU、NPU、LLM 加速与通信仿真的开源工程集合。仓库保留可阅读、可修改、可重新生成工程的源码；体积较大的模型权重、工具链、编译数据库、磁盘镜像和第三方源码快照不进入 Git 历史。

## 工程列表

| 工程 | 平台 | 内容 | 状态 |
|---|---|---|---|
| `de1soc_game_console` | Cyclone V SoC / Quartus | 裸机游戏机与体素 GPU | 已完成板级验证记录 |
| `de1soc_uav_channel_simulator` | Cyclone V SoC / Quartus | 无人机信道仿真与硬件加速 | 含 RTL、软件与验证资料 |
| `de1soc_yolov5_display` | Cyclone V SoC / Quartus | YOLOv5 推理与 VGA 显示 | 已完成端到端验证记录 |
| `de1soc_yolov5_npu` | Cyclone V SoC / Quartus | 29 通道、261 INT8 MAC/周期 NPU | 计算核已板上自检 |
| `de1soc_yolo_npu_verified_baseline` | Cyclone V SoC / Quartus | 早期 NPU 基线 | 历史对照版本 |
| `legacy_de1soc_baremetal_voxel_gpu` | Cyclone V SoC / Quartus | 早期裸机体素 GPU | 历史工程 |
| `legacy_de1soc_doom_soc` | Cyclone V SoC / Quartus | SoC Linux/DOOM 实验 | 历史工程 |
| `legacy_de1soc_minimal_doom` | Cyclone V SoC | 最小化 DOOM Linux 实验 | 仅保留项目自有脚本与代码 |
| `xc7k480t_1p5b` | XC7K480T / Vivado 2022.2 / Vitis HLS | 1.5B LLM FPGA 加速实验 | 硬件链路可运行，数值仍待完整验收 |

每个工程的入口位于 [`projects`](projects)。总体关系、验证等级和恢复说明位于 [`docs`](docs)。

## 仓库边界

本仓库不包含：

- Quartus/Vivado 的编译数据库、缓存和自动生成目录；
- `.sof`、`.bit`、磁盘镜像、根文件系统及预编译 ELF；
- Qwen/YOLO 模型权重、训练检查点和数据集副本；
- Python、Node.js、交叉编译器等可重新安装的工具环境；
- Linux、U-Boot、BusyBox、DOOM、YOLOv5 等第三方源码的重复快照。

这些内容需要根据各工程文档和上游许可证单独获取。部分历史脚本仍保留原开发机路径作为操作记录，移植到其他机器时请通过参数或环境变量替换。

## 开始使用

1. 进入目标工程并阅读其 `README.md` 或 `docs/`。
2. 确认准确的 FPGA 型号、板卡修订版和工具版本。
3. 重新生成 Platform Designer/Vivado IP 输出。
4. 先运行仿真，再执行综合、布局布线和时序检查。
5. 编程前核对器件、线缆、板卡和生成文件。

## 许可证

项目自有代码使用 [Apache License 2.0](LICENSE) 发布。第三方名称、接口和上游依赖仍遵循其各自许可证；详情见 [THIRD_PARTY.md](THIRD_PARTY.md)。
