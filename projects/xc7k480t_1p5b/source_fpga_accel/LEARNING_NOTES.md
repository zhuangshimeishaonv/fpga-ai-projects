# 工程学习笔记

## 1. 哪些是现成基础设施

- XDMA IP 和 Windows 驱动：负责 PCIe 枚举、DMA 通道和 AXI 桥接。
- MIG IP：负责 DDR3 训练、物理接口和 AXI 内存访问。
- AXI Interconnect/SmartConnect：负责多个 AXI 主从设备的地址路由。
- Vivado：负责 RTL/IP 集成、综合、布局布线和 bitstream。
- Vitis HLS：把受约束的 C/C++ 计算描述综合为 RTL IP。

使用这些 IP 不会自动得到 LLM 加速器。它们解决的是“数据怎么进来、存在哪里、总线怎么连接”。

## 2. 项目真正实现的部分

- Qwen 模型权重和量化元数据的布局。
- Transformer 每层计算的数据流和定点格式。
- 复用的矩阵向量乘加阵列。
- 激活、KV cache 和权重在 DDR 中的地址规划。
- Prefill/Decode 控制流程。
- HLS 接口、循环流水和并行度设计。
- 主机与硬件之间的命令协议、加载和结果读取。
- CPU 与 FPGA 的数值验证方法。

其中最有研究价值的是计算阵列、存储访问、数值精度和调度之间的权衡。

## 3. 三个关键名词

**Prefill**

一次处理整个输入 prompt，建立每层 KV cache。它的并行度较高，但需要读取大量权重并处理多个 token。

**Decode**

每次只生成一个新 token，并复用已有 KV cache。它延迟敏感，而且每个 token 都要再次遍历模型权重。

**Processing Element / PE**

执行乘法和累加的硬件单元。本工程通过 `K_LANES` 和 `M_LANES` 形成小型并行阵列，而不是实现带 warp、线程调度和多级缓存的通用 GPU。

## 4. HLS pragma 的硬件含义

- `PIPELINE`：让循环的不同迭代重叠执行，目标指标是 initiation interval（II）。
- `UNROLL`：复制运算硬件，使多个循环迭代同拍执行；会增加 DSP、LUT 和布线压力。
- `ARRAY_PARTITION`：把数组拆成多个存储 bank，提供更多并行读写端口；会增加 BRAM/LUTRAM。
- `DATAFLOW`：让函数或阶段通过 FIFO 并发工作。
- `m_axi`：生成访问 DDR 的 AXI master。
- `s_axilite`：生成主机可写的控制寄存器。

优化不是简单地把并行参数调大。并行乘加必须同时得到足够的 DDR 带宽、片上 bank 和可收敛的布线，否则 DSP 增加了，吞吐却不一定增加。

## 5. 为什么“能输出 token”不代表模型正确

验证至少分五层：

1. **通信正确**：DMA 长度和回读数据正确。
2. **结构正确**：硬件启动、完成并返回合法 token ID。
3. **算子正确**：单个 RMSNorm、MatVec、RoPE、Softmax 与参考一致。
4. **逐层正确**：每层关键张量在容差内一致。
5. **端到端正确**：相同输入的 logits、Argmax 和生成序列一致。

过去日志中的部分 `PASS` 只覆盖前两层。当前项目已经证明架构链路可行，但还没有通过第四、第五层。

## 6. 正确的后续调试方法

1. 固定一个极短 prompt 和确定性 Argmax。
2. 在 CPU 上实现与 FPGA 完全相同的整数舍入、截断、饱和和缩放。
3. HLS C simulation 先与这个定点参考比较。
4. 导出每个算子的少量采样值、最小值、最大值和校验和。
5. 找到第一个不同的算子和元素，而不是只比较最终文本。
6. 对修复建立回归测试。
7. 数值通过后再用 HLS report 和 Vivado timing/utilization report 优化速度。

## 7. 性能优化的观察顺序

1. HLS 循环 II 是否达到目标。
2. DSP 是否真正忙碌，还是等待 DDR。
3. DDR burst 是否连续、对齐并具有足够长度。
4. 权重布局是否与 `K_LANES`/`M_LANES` 的读取方式一致。
5. 中间张量是否能复用片上 BRAM，减少 DDR 往返。
6. Prefill 和 Decode 是否需要不同的数据通路。
7. 增加并行度后时序、布线和 DDR 带宽是否仍能支撑。

本工程当前 WNS 只有 `+0.005 ns`，几乎没有时序余量。任何增加并行度的修改都必须重新检查关键路径和布局布线结果。

