# 架构与资源对照

## 1. 总体数据流

```text
DE1-SoC GPU
Cortex-A9 -> GPU CSR/command ring -> tile/texture raster -> DDR framebuffer -> VGA

DE1-SoC standalone NPU
Cortex-A9 -> lightweight bridge -> local activation/weight banks -> 261-MAC tile

DE1-SoC YOLOv5 display
Cortex-A9 scheduler -> DDR/im2col -> 30-MAC DMA NPU -> decode/NMS/overlay
                                                        |
                                                        +-> reused GPU scanout -> VGA

XC7K480T 1.5B
Windows host -> PCIe XDMA -> MIG DDR3 C0 -> fused Qwen HLS engine -> token result
```

## 2. 关键指标

| 指标 | DE1-SoC GPU | 独立 NPU | YOLOv5 + VGA | XC7K480T 1.5B |
|---|---:|---:|---:|---:|
| FPGA | 5CSEMA5F31C6 | 5CSEMA5F31C6 | 5CSEMA5F31C6 | XC7K480T-2FFG1156 |
| 主工具 | Quartus Lite 25.1 | Quartus Lite 25.1 | Quartus Lite 25.1 | Vivado/Vitis HLS 2022.2 |
| 主要时钟 | GPU 100 MHz，VGA 25 MHz | 100 MHz | NPU 80 MHz，GPU 100 MHz，VGA 25 MHz | 核心目标约 133.33 MHz；MIG/PCIe 多时钟 |
| 算术阵列 | 固定功能渲染 | 261 INT8 MAC/cycle | 30 INT8 MAC/cycle | banked4 prefill 256 并行 MAC；decode tile 64 MAC/cycle |
| 控制端 | Cortex-A9 | Cortex-A9 | Cortex-A9 | Windows XDMA 主机 |
| 外部显示 | 640×480 VGA | 无 | 640×480 VGA | 主机文本 |
| 当前验证 | 游戏硬件回归通过 | 计算核板上自检通过 | 端到端硬件测试通过 | 链路通过，数值未对齐 |

## 3. 已记录资源

### DE1-SoC GPU

- ALM：9,085 / 32,070（28%）
- Registers：12,619
- Memory bits：2,671,840 / 4,065,280（66%）
- RAM blocks：352 / 397（89%）
- DSP：59 / 87（68%）
- Slow 85 °C setup slack：+1.025 ns
- Slow 0 °C setup slack：+0.914 ns

### DE1-SoC 高吞吐独立 NPU

- ALM：7,629 / 32,070（24%）
- Registers：10,375
- Memory bits：552,960 / 4,065,280（14%）
- RAM blocks：90 / 397（23%）
- DSP：87 / 87（100%）
- Slow 85 °C setup slack：+0.332 ns
- Hold slack：+0.216 ns

### XC7K480T banked4 最终实现

- Slice LUTs：150,798 / 298,600（50.50%）
- Slice registers：160,012 / 597,200（26.79%）
- Block RAM tile：468.5 / 955（49.06%）
- DSP：870 / 1,920（45.31%）
- Bonded IOB：239 / 400（59.75%）
- GTXE2 channel：4 / 32（12.50%）
- Route：343,739 / 343,739 routable nets 完整布线，0 routing error
- WNS：+0.005 ns
- TNS：0 ns
- WHS：+0.016 ns
- THS：0 ns

XC7K480T 的 DRC 报告有 741 条 warning，主要是 DSP pipeline、RAM async
control 和配置电压属性告警；没有阻止 bitstream 生成的 error。时序报告
同时存在跨时钟 methodology critical warning，继续修改时必须重新审查
clock interaction，不能只看 WNS。

## 4. 复用边界

- 从游戏机工程复用 GPU 时，只复用 GPU RTL、Platform Designer 组件、
  Quartus top-level 接线和 GPU ABI；不要把游戏资源、TF 启动实验或游戏
  软件一起复制到新项目。
- 从独立 NPU 移植 261-MAC tile 到 YOLOv5 工程时，必须重新评估全部 87
  DSP、RAM bank 数、DMA 带宽、跨时钟和 GPU/VGA 资源，不能直接替换。
- XC7K480T HLS IP 的指针宽度、AXI 地址、模型布局和 metadata 定点格式
  是一个整体 ABI。改变任一项都需要重新导出 IP、实现 bitstream 并重编
  主机运行时。

