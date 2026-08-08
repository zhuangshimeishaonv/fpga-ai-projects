# NPU register map

Physical HPS address: `0xFF200000`  
Avalon address units: 32-bit words

| Offset | Name | Access | Meaning |
|---:|---|---|---|
| `0x00` | ID | R | `0x4E505531` (`NPU1`) |
| `0x04` | CAPS | R | `0x00080040`: 8 lanes, 64 elements |
| `0x08` | CONTROL | W | bit 0 start, bit 1 clear flags, bits 9:8 opcode |
| `0x0C` | STATUS | R | bit 0 busy, bit 1 done, bit 2 error |
| `0x10` | LENGTH | R/W | 1–64 elements |
| `0x14` | BIAS | R/W | signed 32-bit bias |
| `0x18` | RESULT_RAW | R | signed 32-bit dot-product result |
| `0x1C` | RESULT_OUTPUT | R | raw result or ReLU result |
| `0x20` | CYCLES | R | cycles used by the last command |
| `0x24` | JOB_COUNT | R | completed command count |
| `0x40–0x7C` | ACTIVATION | R/W | 64 packed signed INT8 activations |
| `0x80–0xBC` | WEIGHT | R/W | 64 packed signed INT8 weights |

Opcodes:

- `1`: signed INT8 dot product with signed 32-bit accumulation.
- `2`: dot product followed by ReLU (`max(result, 0)`).

The current five-stage block pipeline processes eight elements at a time.
Therefore, command latency is `5 × ceil(length / 8)` fabric cycles.
