# H/D 与 MATLAB 偏差根因报告

日期：2026-08-01

## 结论

首要根因不是 PL 卷积、PL 模型流水线、CORDIC 或 UDP 传输，而是从原
Vitis C 工程继承的 `generateh()` 未初始化局部数组错误：

```c
float h[num_points * I];
...
h[i * I] = h1;
...
sum_h += h[i * I + j];
```

MATLAB 原函数在进入循环前执行 `h = zeros(x,I)`，最后一个分量的代码又
写入 `h(i,1)`，因此 `h(i,I)` 保持确定的零。C 移植保留了写入第 1 列的
行为，却遗漏了数组清零，导致 `h[i*I+I-1]` 未赋值便参与求和。

在 Cortex-A9 当前运行时栈布局中，这个未初始化元素在 40 个导出快照中的
35 个恰好接近 `1.0f`。于是 `He`（海面高度）及接收端 Z 坐标多数快照比
PC/MATLAB 路径高约 1 m，随后污染传播距离 D，并通过载波相位放大为明显的
复数 H 偏差。

## 第一个分叉点

抓取板端实时 `GET_CLUSTER_SCENE`，并在 PC 以相同冻结随机流运行同一 C
模型，逐 bit 比较轨迹：

- Tx X/Y/Z：全部逐 bit 相同；
- Rx X/Y：全部逐 bit 相同；
- Rx Z 与 `sea_h`：从第 0 帧开始分叉；
- 典型第 0 帧：板端 `sea_h=1.0290327 m`，PC 为 `0.029032735 m`；
- 典型第 0 帧：板端 `RxZ=11.029033 m`，PC 为 `10.029033 m`。

这证明差异发生在 `generateh()`，早于 LoS/散射路径几何、H/D 压缩、
CORDIC 和卷积。

## D 的证据

使用板端导出的 Tx/Rx 坐标独立重算 LoS：

- 板端 D0 与坐标欧氏距离/c 的最大残差：`6.86e-14 s`；
- PC D0 与坐标欧氏距离/c 的最大残差：`8.16e-14 s`；
- 板端与 PC 的 D0 差异由这 1 m 高度偏移解释后，最大剩余仅
  `6.92e-05 ns`；
- 相关系数：`0.9999999697`。

因此 LoS 距离函数本身没有产生主要误差，D 是被错误输入高度污染的。

全路径板端相对 MATLAB 的 D 误差虽然只有：

- 最小 `-0.68189365 ns`；
- 最大 `+0.29911007 ns`；
- RMS `0.26840592 ns`；

但当前载波为 250 MHz，亚纳秒误差会直接变成显著相位误差。

## H 的放大机制

模型通过 `theta = 2*pi*fc*D` 生成 H 的载波相位。实测：

- 原始 H NMSE：`-7.11328575 dB`；
- H 相位误差 RMS：`0.421609044 rad`；
- 由 `2*pi*250 MHz*(D_board-D_matlab)` 预测的相位误差 RMS：
  `0.421611033 rad`；
- 两者相关系数：`0.99999994`；
- 按 D 差异校正板端 H 相位后，H NMSE 改善到 `-86.008079529 dB`。

所以 H 看似“差很多”的直接原因，是小 D 偏差被 250 MHz 载波相位放大，
不是 H 幅值或卷积器发生了同等量级的错误。

## 已排除模块

- 板端 H 输入到 PL 固定点卷积与软件固定点参考逐样本一致：512/512；
- 板端 H 浮点卷积与 PL 结果 NMSE：`-111.073 dB`；
- ARM 浮点模型流水线与 PL MPL2 流水线的 H、D 文件 SHA-256 均相同；
- PL CORDIC 与同板 ARM libm：H NMSE `-157.520 dB`，D bit-identical；
- PC 普通编译与 `-ffreestanding -fno-builtin -O3`：H/D bit-identical。

## 正确修复原则

为了严格复现当前 MATLAB 黄金结果，应先把 C 中的 `h` 数组显式清零，
并保留 MATLAB 当前“最后分量写入第 1 列”的语义。直接把赋值改成
`h[last_idx] = h1` 会修正算法索引，但会同时改变 MATLAB 黄金模型语义，
不能在未同步修改 MATLAB 并重新生成黄金数据时混用。

修复后必须重新在 Cortex-A9 实机生成 H/D，并以 MATLAB 原始 double 结果
做端到端复验；不能只用 PC 本机 C 结果验收，因为未初始化栈在 PC 上曾经
偶然表现为零，掩盖了该错误。

## 诊断产物

- `board_cluster_scene.bin`：板端实时轨迹/簇数据；
- `native_cluster_scene.bin`：PC 相同冻结随机流轨迹/簇数据；
- `scripts/capture_cluster_scene.ps1`：板端场景抓取脚本；
- `scripts/diagnose_native_cluster_scene.sh`：PC 对照场景生成脚本。
