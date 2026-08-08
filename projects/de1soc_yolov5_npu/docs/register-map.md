# NPU register map

HPS lightweight-bridge base: `0xFF200000`  
Avalon addresses in RTL are 32-bit words; offsets below are HPS byte offsets.

| Byte offset | Name | Access | Meaning |
|---:|---|---|---|
| `0x0000` | ID | R | `0x4E505532` (`NPU2`) |
| `0x0004` | CAPS | R | `0x091D5700`: 9 lanes, 29 outputs, 87 DSPs |
| `0x0008` | PEAK_MAC | R | `261` MAC/cycle |
| `0x0010` | CONTROL | R/W | bit 0 start, bit 1 clear flags, bits 9:8 opcode |
| `0x0014` | STATUS | R | bit 0 busy, bit 1 done, bit 2 error |
| `0x0018` | K_GROUPS | R/W | 1–256 groups; each group is 9 MACs/output |
| `0x001C` | CYCLES | R | cycles used by the last command |
| `0x0020` | JOB_COUNT | R | completed command count |
| `0x0024` | MAC_COUNT | R | MACs issued by the last command |
| `0x0400–0x0470` | BIAS[0:28] | R/W | signed 32-bit output biases |
| `0x0500–0x0570` | RESULT[0:28] | R | signed 32-bit results |
| `0x1000–0x13FC` | ACT_LO[0:255] | W | packed lanes 0–3 |
| `0x1400–0x17FC` | ACT_MID[0:255] | W | packed lanes 4–7 |
| `0x1800–0x1BFC` | ACT_HI[0:255] | W | lane 8 in bits 7:0 |

Weight bank `b` (`0 ≤ b < 87`) begins at byte offset
`0x4000 + b × 0x400`. Entry `g` (`0 ≤ g < 256`) is at an additional
`g × 4` bytes and packs three signed INT8 weights in bits 23:0. Banks
`3c`, `3c+1`, and `3c+2` feed output channel `c`.

Opcodes:

- `1`: signed INT8 dot product with signed 32-bit bias/accumulation.
- `2`: dot product followed by ReLU.

Command latency is `K_GROUPS + 4` fabric clocks; steady-state throughput is
261 MAC/cycle.
