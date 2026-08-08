# 体素游戏 Stage1 与输入版 SOF 上板指引

> 生成日期:2026-07-26
> 对应交接说明书第 20 节任务 2–12。本次改动只涉及 Stage1 软件和 JTAG 脚本,
> **没有改任何 RTL/Qsys/QSF/SDC,不需要重新编译 Quartus,也不需要重建 Stage0。**

## 0. 本次交付内容

| 文件 | 状态 | 说明 |
|---|---|---|
| `software/stage1/stage1.c` | 重写 | 可玩体素游戏:输入轮询、第一人称相机、方块世界、重力/碰撞、raycast 破坏/放置、hotbar;所有除法自带实现,不依赖 libgcc |
| `software/stage1/build/stage1.{elf,bin,map}` | 已构建 | 云端 clang 18 (`armv7a-none-eabi`, lld) 产物,已验证入口/BSS/无未定义符号 |
| `scripts/jtag_halt_verify.cfg` | 新增 | 阶段 1:halt CPU0 并验证 curstate/寄存器可读 |
| `scripts/halt_and_verify_hps.ps1` | 新增 | 阶段 1 runner,成功后写入 `halt_evidence.txt` |
| `scripts/program_sof_and_run_stage0.ps1` | 新增 | 阶段 2:无新鲜 halt 证据直接拒绝编程 SOF(ERR-052 硬门) |
| `scripts/remote_run_gpu_gate.ps1` | 重写 | 改为两阶段编排器,不再直接 quartus_pgm |
| `scripts/jtag_load_stage1.cfg` | 更新 | 适配连续渲染:halt 后等 GPU 排空、doorbell 补写、帧数上限 5000、打印输入 CSR |
| `scripts/jtag_watch_input.cfg` | 新增 | 只读输入 CSR 观察器,30 秒采样,用于物理输入 gate |
| `tools/preview_game/*.png` | 新增 | 主机预览验证截图(见第 4 节) |

## 1. 游戏操作(PS/2 键盘 + 板上按键)

| 输入 | 动作 |
|---|---|
| W/S/A/D | 前后左右移动 |
| 方向键 左/右 | 转向 yaw |
| 方向键 上/下 | 抬头/低头,pitch 限制约 ±82° |
| Space | 跳跃(着地时) |
| Shift | 潜行(慢速) |
| E | 破坏选中方块(按住自动连发;y=0 基岩不可破坏) |
| Q | 放置 hotbar 当前材料(不会把自己封在方块里) |
| KEY0 / KEY1 | hotbar 下一格 / 上一格 |

世界 32×16×32,地形/树木确定性生成;准星所指 5 格内方块显示黑色选中框。

## 2. 构建(已完成,可直接上传)

`software/stage1/build/` 中已有云端构建产物(clang 18 `-target armv7a-none-eabi
-mcpu=cortex-a9 -mfloat-abi=soft -marm -O2 -ffreestanding`,ld.lld + llvm-objcopy):

```text
stage1.bin  12,171 B
SHA-256     5ED47785A344F2F7FE6F748EC002904D4F37497A486A6809FC243E04C429380B
```

已验证:入口 0x01000000、`__bss_start__=0x01002F8C`/`__bss_end__=0x01007068`
由 start.S 清零、`llvm-nm -u` 无未定义符号(变量除法均为自带 `sdiv32/udiv32`,
无 `__aeabi_*` 依赖)、栈顶 0x01800000 不变。

如想改用 WSL GCC 重建(结果等价,SHA 会不同,以实际上传文件的 SHA 为准):

```powershell
wsl bash -lc "/mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu/scripts/build_stage1.sh"
```

（可选)主机预览复验:

```powershell
wsl bash -lc "cd /mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu/software/stage1 && gcc -O2 -DHOST_PREVIEW -o /tmp/stage1_host stage1.c && /tmp/stage1_host /tmp/spawn.bin && cd ../../tools && python3 rasterize_commands.py /tmp/spawn.bin /tmp/spawn.png"
```

## 3. 上板顺序(严格照做)

前置:板卡已按 KEY7/KEY5 或断电重启恢复(已确认)。断电会清掉易失 SOF,
所以本次必须重新编程 SOF——这正好走一遍新的两阶段硬门。

### 3.1 上传(本地执行,先设置 `$env:FPGA_SSH_PASSWORD`)

```powershell
python .\scripts\remote_upload.py `
  .\software\stage1\build\stage1.bin        C:/Users/viva/de1soc_gpu_gate/stage1.bin `
  .\scripts\jtag_halt_verify.cfg            C:/Users/viva/de1soc_gpu_gate/jtag_halt_verify.cfg `
  .\scripts\halt_and_verify_hps.ps1         C:/Users/viva/de1soc_gpu_gate/halt_and_verify_hps.ps1 `
  .\scripts\program_sof_and_run_stage0.ps1  C:/Users/viva/de1soc_gpu_gate/program_sof_and_run_stage0.ps1 `
  .\scripts\remote_run_gpu_gate.ps1         C:/Users/viva/de1soc_gpu_gate/remote_run_gpu_gate.ps1 `
  .\scripts\jtag_load_stage1.cfg            C:/Users/viva/de1soc_gpu_gate/jtag_load_stage1.cfg `
  .\scripts\jtag_watch_input.cfg            C:/Users/viva/de1soc_gpu_gate/jtag_watch_input.cfg
```

上传后在两端对比 SHA-256(说明书 14.1)。期望值:

```text
SOF     08E876301BF423B816C8AA4BF1B472E93C0270EA86FE0420303861A48CC45E31
stage0  5AE345EE5D72E8AEC95E6156C4CD1D15DE1D0D7D8E93CBF763437457D2EF6E3F
stage1  5ED47785A344F2F7FE6F748EC002904D4F37497A486A6809FC243E04C429380B
```

远程端校验:

```powershell
Get-FileHash C:\Users\viva\de1soc_gpu_gate\stage1.bin -Algorithm SHA256
```

### 3.2 阶段 1 + 阶段 2:halt 硬门 → SOF → Stage0 全 gate(远程执行)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File C:\Users\viva\de1soc_gpu_gate\remote_run_gpu_gate.ps1 `
  -ExpectedSofSha256 08E876301BF423B816C8AA4BF1B472E93C0270EA86FE0420303861A48CC45E31 `
  -ExpectedBinSha256 5AE345EE5D72E8AEC95E6156C4CD1D15DE1D0D7D8E93CBF763437457D2EF6E3F
```

期望:`HPS_HALT_VERIFIED` → `HPS_HALT_PHASE1_PASS` → SOF 编程 →
`GPU_GATE_LWH2F_CSR_PASS` … `GPU_GATE_FULL_HARDWARE_PASS`,
以及 idle 输入读数 `GPU_INPUT state=0x00000000 …`(SW 全部拨下时)。
若阶段 1 失败:**不要编程 SOF**,按说明书第 13 节做物理复位后重来。

### 3.3 物理输入 gate(远程执行,人在板边)

```powershell
& 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe' `
  -f C:\Users\viva\de1soc_gpu_gate\jtag_watch_input.cfg
```

30 秒内依次:按住 W(bit0)、按 KEY0(bit12)、拨 SW0(bit16)、按方向键。
确认 `state` 出现对应位、`events` 递增、`errors` 不异常增长。

### 3.4 加载 Stage1 游戏

```powershell
& 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe' `
  -f C:\Users\viva\de1soc_gpu_gate\jtag_load_stage1.cfg
```

期望:`STAGE1_MAILBOX magic=0x56585431 frames=… fault=0x00000000` →
`STAGE1_GPU head=tail` → `STAGE1_INPUT …` → `STAGE1_VOXEL_GAME_RUNTIME_PASS`,
VGA 显示第一人称方块世界(出生在中心附近最高的山顶上),键盘可操作。

## 4. 主机预览已验证的行为(云端,2026-07-26)

全部使用与 PL 相同规则的参考光栅器 `tools/rasterize_commands.py` 复验:

- 出生画面:地形/准星/9 格 hotbar 完整,320×240 全覆盖(`preview_spawn.png`)
- 四方向移动位移正确;撞墙停止(AABB 碰撞)
- 左右转向 yaw 正确回绕;pitch 在 ±58 单位(约 ±82°)处钳位
- 跳跃:离地上升 → 落回原高度 grounded=1
- 破坏:选中框方块被移除,露出坑壁(`preview_break.png`)
- 放置:面向墙面放置成功;会把玩家困住的放置被拒绝
- 挖到底:连续破坏至 y=1,y=0 基岩不可破坏,无坠落穿地
- hotbar:KEY0×3 + KEY1×1 后选中第 2 格,高亮正确
- 树木:木干+树叶正确渲染(`preview_trees.png`)
- 约 4000 tick 混合输入 fuzz:命令流全部合法,无越界,无 GPU 非法命令
- 每帧命令量实测 1.3–9.5 KB(远小于 4 MiB 环),三角形 40–300 个

## 5. 已知限制(后续演进,见说明书 15.3/15.4)

- 平色 + 面朝向明暗,无纹理(纹理需要 RTL 升级,先过可玩 gate)
- 恒定深度三角形(未用硬件的平面深度插值),贴近斜视时偶有像素级遮挡误差
- 视距 12 格,边缘无雾,远处地形边缘可见"悬浮"接缝
- 帧率与场景复杂度相关;转向速度按 tick 计,若上板手感过快/过慢,
  调 `TURN_SPEED`/`WALK_SPEED`/nop 延时即可(只改 Stage1,无需动 SOF)
