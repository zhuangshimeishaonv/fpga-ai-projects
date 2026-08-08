# DE1-SoC 实机演示视频检查点（2026-08-02）

## 交付物

- 视频：[de1soc_teacher_demo.mp4](../output/video/de1soc_teacher_demo/out/de1soc_teacher_demo.mp4)
- 分辨率：1920×1080，30 fps，约 60.05 s，H.264
- 文件大小：13,759,667 bytes
- SHA-256：`49FDCFADECC1BF7C73D06FD2E90124E525B8F9624656D2415CEB6F359A343D1A`

## 素材来源

视频中的板卡画面不是仿真截图，而是从正在运行的 DE1-SoC 实机 VGA framebuffer 读取的 RGB565 帧，之后只做了无损尺寸保持的 PNG 封装：

- `verification/hardware/20260802_board_matlab_evidence/video_capture/frame01_page0.png`
- `verification/hardware/20260802_board_matlab_evidence/video_capture/frame21_page0.png`
- `verification/hardware/20260802_board_matlab_evidence/video_capture/frame40_page0.png`
- `verification/hardware/20260802_board_matlab_evidence/video_capture/frame21_page2.png`

采集时板端运行的是最终裸机程序 `software/channel_runtime/build/channel_runtime.bin`，配置为 A2G 基线、40 个有效快照、80 路路径。采集结束后已将板端显示页恢复到 page 0。

## 视频内容

1. 开场：DE1-SoC 无人机信道硬件模拟器和验证目标。
2. 实机 page 0：ADC0/ADC1 波形、CIR、采样计数、DAC 错误和 H/D 固定状态。
3. 实机快照 1、21、40：展示轨迹/快照变化以及 CIR 随信道状态变化。
4. 实机 page 2：TX/RX 轨迹和簇生灭三维画面；簇坐标保持固定，只有新生/存活/消亡状态变化。
5. MATLAB 对比证据：板端与 MATLAB 的 H/D 数据散点、误差图和测试指标。

## 数值证据

- H NMSE：`-157.510 dB`
- D 最大误差：`0 sample`
- 路径掩码：完全一致
- 簇最大漂移：`0 m`
- MATLAB 自动测试：`4 Passed`

## 重现视频

在 `output/video/de1soc_teacher_demo` 目录执行：

```powershell
& .\\node_modules\\.bin\\remotion.cmd render src\\index.ts De1SocTeacherDemo out\\de1soc_teacher_demo.mp4 `
  --codec=h264 --crf=18 --concurrency=4 `
  --browser-executable="C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe"
```

