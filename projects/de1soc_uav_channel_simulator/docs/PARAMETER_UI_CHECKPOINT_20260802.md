# 参数对应与中文界面检查点（2026-08-02）

## 本检查点目标

- 验证轨迹和其他物理参数变化后，DE1-SoC 实时生成的 H/D 与 PC 参考一致。
- 让板端参数页能够修改接收/发射轨迹、时长、模型采样率、双方速度和载波频率。
- 将 VGA 界面压缩为 7 个有效页面，使用中文为主、必要缩写和单位保留英文。
- 非逐帧页面不显示或响应快照切换，移除 PC comparison 等板端无关页面。

## 板端有效页面

| 页码 | 页面 | 快照选择 |
|---:|---|---|
| 0 | 实时总览、ADC0/ADC1、当前 CIR | KEY2/KEY3 |
| 1 | 全时段 PDP 热图 | 无 |
| 2 | 三维收发轨迹与簇生灭 | KEY2/KEY3 |
| 3 | 全时段 H/D 统计 | 无 |
| 4 | 当前快照频率响应 H(f) | KEY2/KEY3 |
| 5 | PL 卷积输入、复数输出与自检 | 无；KEY3 重新运行卷积 |
| 6 | 模型参数设置 | KEY0/1 选择，KEY2/3 修改或确认 |

旧的场景测试、独立自检和 `RUN PC COMPARISON` 页面不再位于导航或渲染映射中。

## 可调参数与固定约束

可调参数：RX track、TX track、duration、model rate、RX speed、TX speed、carrier frequency。

固定参数：80 条输出路径、20 个初始簇。原 Vitis 算法虽然有 `Nc0` 输入，但内部仍以 `MAX_CLUSTERS=20`、`cnt=19` 和 20 簇随机流布局实现；非 20 值会产生平台相关的未完整初始化状态，因此不作为有效物理参数开放。运行时和 MATLAB 客户端都明确拒绝非 20 初始簇。

## MATLAB/板端对比结果

测试文件：`host/matlab/tests/BoardParameterCorrespondenceTest.m`

| 用例 | H NMSE (dB) | D 最大误差（100 MS/s 样点） | 路径掩码 |
|---|---:|---:|---|
| baseline | -156.869947 | 0 | 一致 |
| RX 直线轨迹 | -156.488019 | 0 | 一致 |
| TX 圆轨迹 | -149.282092 | 0 | 一致 |
| RX 速度变化 | -159.686579 | 0 | 一致 |
| TX 速度变化 | -155.525467 | 0 | 一致 |
| 时长/模型率变化 | -155.418569 | 0 | 一致 |
| 载波 500 MHz | -158.088181 | 0 | 一致 |

全部 13 个 MATLAB 参数化断言通过，0 failed、0 incomplete。每个非基线配置的板端数据均与基线不同，证明参数不是只改界面文字。

## 关键实现

- `software/channel_runtime/channel_runtime.c`
  - 7 页中文 UI、UTF-8/16×16 中文字库、统一页签。
  - 参数编辑、冻结数据集与按页面启用的快照控制。
  - 2048 次稳定采样的软件按键消抖，避免毛刺跨页或误恢复默认值。
  - 双通路诊断参考缓冲区移到 `0x03e00000/0x03f00000`，避免与 PL 工作区重叠。
- `scripts/generate_chinese_font.py`
  - 从运行时源码扫描中文字并生成 `generated/chinese_font_16.h`。
- `scripts/capture_parameter_sweep.py`
  - 自动配置板端、等待模型完成、获取 H/D 并保存 CRC/元数据。
- `host/matlab/comparePackedHd.m`
  - 计算 H NMSE、D 样点误差和有效路径掩码一致性。

## 构建产物

- `software/channel_runtime/build/channel_runtime.bin`
- SHA-256：`2D55839945495ACBF226A33BF3918A6DC4EE78E1EDB04414C2F4A595CE97FD00`
- 大小：7,407,432 bytes
- 本检查点只更新 Cortex-A9 裸机程序；PL SOF 未变化。

## 实机显示检查

通过 JTAG 从当前可见双缓冲逐页读取 640×480 RGB565 显存，并转换为 PNG。7 页均已确认标题、中文、曲线和面板完整，无裁切、重叠或旧 PC comparison 页面。

- 汇总图：`verification/hardware/20260802_ui_release/contact_sheet.png`
- 单页图：同目录 `page0.png` 至 `page6.png`
- 最终板端状态已恢复 baseline 配置和总览页，板端 CRC32 为 `86417A3C`。
