# 原 Vitis / Vivado 实现审计与 DE1-SoC 移植基线

## 1. 权威实现来源

本工程的信道算法不得从 MATLAB 数据文件、绘图结果或预生成 H/D
反向臆测。功能与执行顺序以以下原工程文件为准：

| 内容 | 原工程文件 | SHA-256 |
|---|---|---|
| 信道模型主程序 | `E:\UAV_Channel_Simulator_Package\02_ZYNQ_PS_PL_Project\vitis_workspace_test\uavtest2_eth\src\uavground.c` | `1A243AB03D69FE5C482DF78E779786705705D7907C0F734DF49605A72C6ADEF2` |
| UDP 批量传输 | `...\src\eth_bulk.c` | `6389E8AF95FBBF49B33B974B0385817B14675EB15AE863FE4BF66DCA047CC7A1` |
| PL 卷积驱动 | `...\src\pl_channel_convolution.c` | `C10F47328A07E1C8294A70375BE5428C354FFAF02962CA045DE630BCBBCBD1C5` |
| Vivado Block Design | `E:\UAV_Channel_Simulator_Package\02_ZYNQ_PS_PL_Project\project_1.srcs\sources_1\bd\system_ax7z100\system_ax7z100.bd` | `7A50516C2D426A64F19176FAAA3D7F09A5EAE02CF671BBC293763E5212C6A7BA` |
| 原 PL 卷积数据通路 | `...\ip_repo\pl_channel_convolver_1_0\src\pl_channel_convolver_stream.v` | `DF3BBDCABE9CFF1AAC4969C92710C1F87F3A25D0316F0ADD0911403B50CC533D` |
| 原 PL 卷积控制接口 | `...\ip_repo\pl_channel_convolver_1_0\src\pl_channel_convolver_axi_lite.v` | `A62B0E60D237604D166D40874763DCFC025357BAA41A77B3EB3637F9D7E56623` |

MATLAB只承担：

1. 上位机参数配置和 UDP 收发；
2. 展示板上返回的 H、D、卷积结果和信道图；
3. 用相同参数与固定随机序列做数值回归；
4. 不作为板上运行时的 H/D 数据源。

## 2. 原 Vivado Block Design 的真实结构

原设计器件是 Zynq-7000 `xc7z100ffv900-2`，软件运行在 PS7
Cortex-A9。Block Design 包含：

```text
PS7 Cortex-A9
  M_AXI_GP0
    -> AXI DMA @ 0x40400000        (CORDIC 控制)
    -> AXI DMA @ 0x40410000        (卷积控制)
    -> PL convolver @ 0x40000000   (卷积寄存器)

PS7 DDR
  S_AXI_HP0
    <- CORDIC DMA MM2S/S2MM
    <- convolution DMA MM2S/S2MM

CORDIC path:
  DDR -> AXI DMA MM2S -> CORDIC S_AXIS_PHASE
      -> CORDIC M_AXIS_DOUT -> AXI DMA S2MM -> DDR

Convolution path:
  DDR -> AXI DMA MM2S -> pl_channel_convolver.s_axis
      -> pl_channel_convolver.m_axis -> AXI DMA S2MM -> DDR
```

CORDIC的原始配置：

- `Functional_Selection = Sin_and_Cos`
- `Data_Format = SignedFraction`
- 输入宽度32位，输出宽度32位
- 16次迭代
- Blocking流控
- 输入TLAST传递至输出

时钟边界：

- FCLK0约100 MHz：CORDIC和对应DMA；
- FCLK1约50 MHz：原卷积核和对应DMA；
- Cortex-A9约666.7 MHz；
- DDR容量1 GiB，HP0映射完整低1 GiB。

原卷积IP不是信道模型生成器。它接收已经生成的H和D，并进行
分段时变多径卷积。原始限制为最多4个快照/批、80条路径，
系数Q1.15，内部48位累加。

## 3. 原 Vitis 程序的板上生成顺序

入口是 `uavground.c:2367`。关键阶段及原源码位置如下：

1. 初始化平台、lwIP、CORDIC DMA和卷积DMA：`2367-2404`；
2. 接收9个配置整数
   `tp le sr r_speed t_speed t_tp num_col Nc0 fc`：`1947-2020`；
3. 初始化模型参数：`794-945`；
4. 生成收发轨迹、海面高度：`2408-2443`；
5. 生成K因子二维随机场，执行指数相关滤波和高度插值：
   `2452-2502`；
6. 生成DS随机场、相关滤波和高度插值：`2513-2557`；
7. 生成AAoA/AAoD/EAoA/EAoD随机场、滤波和高度插值：
   `2597-2702`；
8. 建立普通簇与波导簇的初始状态：`2733-3122`；
9. 按时间快照更新簇生灭、几何位置、角度、传播距离和时延：
   `3243-3887`；
10. 计算路径功率：`4005-4025`；
11. ARM计算每条射线相位，DMA送入PL CORDIC，读取sin/cos并叠加：
    普通路径`4026-4113`，波导路径`4114-4201`；
12. ARM执行Rice分量组合与H归一化：`4202-4228`；
13. 组合最终 `H[t][path]` 与 `g_D[t][path]`，生成簇场景，
    注册给UDP服务：`4229-4268`；
14. 用户命令触发PS参考卷积或PL卷积：`4269-4346`。

因此，原工程的职责边界是：

```text
参数/随机序列
    -> ARM信道模型
    -> ARM生成相位
    -> PL CORDIC
    -> ARM射线叠加、归一化、生成H/D
    -> PL卷积
    -> ARM UDP返回
```

`randn_gen.c`和`rand_gen.c`是固定随机输入序列，不是预先算好的
H/D。为了逐步移植时可重复比较，允许把它们作为模型输入保留；
禁止把 `channel_hd_last.mat` 或生成的H/D数组作为正式运行输入。

## 4. 原模型的关键尺寸与布局

- `MAX_TIME = 141`
- 初始簇 `MAX_CLUSTERS = 20`
- 预留新增簇 `ADD_CLUSTERS = 200`
- 每簇射线 `CLUSTER_RAYS = 10`
- 内部H、D行跨度为220
- 对外路径数由运行参数 `num_col` 决定，当前典型值80
- 轨迹点数为 `ceil(track_length * sample_rate) + 1`
- 二维大尺度参数网格为 `200 x 200`
- 高度插值网格为 `200 x 200 x 20`

最终网络数据布局：

```text
H: [snapshots][row_stride=220], 每元素 {float real, float imag}
D: [snapshots][row_stride=220], 每元素 float seconds
```

原卷积流输入次序：

1. 输入波形；
2. `num_snapshots * num_paths` 个 `{imag_q15, real_q15}`；
3. 同数量的采样点时延，`0xffff`表示无效；
4. 输出复数卷积序列。

## 5. 当前 DE1-SoC 工程中已经确认的错误边界

`software/channel_runtime/channel_runtime.c` 当前包含
`generated/channel_golden_data.h`，原先在 `load_all_snapshots()`（现已
明确改名为 `load_reference_snapshots()`）中把
预生成的41×80延迟与系数写入 `channel_accelerator` 的快照RAM。
原先的 `initialize_golden_buffers()`（现已明确改名为
`initialize_reference_playback_buffers()`）还把预生成浮点H/D复制到
UDP缓冲区。

这条路径仅验证了：

- HPS到PL寄存器写入；
- PL快照RAM保存和读回；
- 卷积核使用快照；
- VGA/UDP能够显示或返回这些数据。

它没有验证：

- 轨迹生成；
- K/DS/角度相关场；
- 簇生灭；
- 几何和时延；
- 路径功率和相位；
- 板上动态H/D生成。

当前 `channel_model_engine.sv` 是通用标量微码实验核，没有实现
`uavground.c` 的上述阶段，也没有把计算结果写入H/D或快照RAM。
它不能作为“模型已经硬件化”的证据。

## 6. 正确的 DE1-SoC 迁移边界

第一阶段先保证算法来源正确：

```text
UDP参数
  -> DE1-SoC Cortex-A9上的原Vitis模型移植层
  -> DE1-SoC PL CORDIC
  -> H/D写入HPS DDR和PL快照RAM
  -> 当前高吞吐卷积核
  -> UDP/VGA
```

第二阶段再按原调用边界逐项将CPU批量循环硬件化：

1. `Exp_filter`：固定半径4的二维相关滤波；
2. `Corr_Altitudes`：20层线性插值；
3. 随机流变换：高斯、指数、截断高斯和泊松；
4. 轨迹、旋转、球坐标、椭球离散与传播距离；
5. 普通/波导簇生灭状态机；
6. 路径时延、功率、相位和归一化；
7. 直接把H/D结果写入DDR及卷积快照RAM。

每替换一个阶段，都用原Vitis阶段输出做逐元素回归，然后才允许
删除对应ARM实现。MATLAB只读取同一结果做最终NMSE/统计量验收。

## 7. 验收时必须区分的三种模式

- `REFERENCE_PLAYBACK`：加载黄金H/D，只能用于链路回归；
- `ARM_MODEL`：在DE1-SoC ARM上执行原模型并生成H/D；
- `PL_MODEL`：PL按同一模型生成H/D，ARM只提交描述符。

正式验收只接受 `ARM_MODEL` 与 `PL_MODEL`。任何屏幕或UDP结果必须
同时报告当前数据源模式，防止再次把回放数据误认为实时模型数据。
