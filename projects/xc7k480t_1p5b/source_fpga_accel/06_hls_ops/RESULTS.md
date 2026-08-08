# Verification and synthesis results

Tool: Vitis HLS 2022.2, target `xc7k480tffg1156-2`, target clock 7.5 ns.
These are HLS estimates before Vivado placement and routing.

## C simulation

The final CSim completed with zero errors:

| Test | Result |
| --- | --- |
| RMSNorm, lengths 13/128/384/2048 and amplitudes 0.02/0.5/2.5/20 | max abs 0.00340000, RMSE 0.00092739 |
| RoPE, 7 tokens x 32 features | max abs 0.00048444, RMSE 0.00027601 |
| Softmax, lengths 13/128/2048 plus extreme logits | max abs 0.00005317, RMSE 0.00000365, max sum error 47 UQ0.16 LSB |
| SwiGLU, length 384 | max abs 0.00225030, RMSE 0.00073396 |
| Elementwise multiply | bit-exact |
| Residual/requantization | bit-exact |
| Zero and over-limit length guards | pass |

The log is at
`transformer_ops_csim_prj/solution1/csim/report/rmsnorm_accel_csim.log`.

## HLS synthesis

| Top | Est. period | Est. Fmax | BRAM18K | DSP48 | FF | LUT | Main loop II / depth |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `rmsnorm_accel` | 5.475 ns | 182.65 MHz | 1 | 6 | 4000 | 9501 | sum 1/6, MSB scan 1/1, apply 1/11 |
| `rope_accel` | 5.475 ns | 182.65 MHz | 0 | 10 | 2859 | 7017 | 1/9 |
| `softmax_accel` | 5.475 ns | 182.65 MHz | 4 | 3 | 3444 | 5811 | max 1/3, exp 1/8, normalize 1/7 |
| `swiglu_accel` | 5.475 ns | 182.65 MHz | 1 | 4 | 2908 | 7259 | 1/17 |
| `elementwise_mul_accel` | 5.475 ns | 182.65 MHz | 0 | 1 | 2272 | 6659 | 1/8 |
| `residual_requant_accel` | 5.475 ns | 182.65 MHz | 0 | 4 | 3235 | 7653 | 1/14 |

If all six independent IPs are instantiated simultaneously, the sum of the
individual HLS estimates is 6 BRAM18K, 28 DSP48, 18,718 FF, and 43,900 LUT.
Sharing AXI infrastructure or dispatching multiple operations through one core
can reduce wrapper cost later. The build log contains no HLS errors and all
loop constraints are satisfied.

## Exported IP

| Archive | Bytes | SHA256 |
| --- | ---: | --- |
| `elementwise_mul_accel.zip` | 127063 | `C1C794C551BF5B123A718916A64E3850EFC4C34D8C20A6944B8F30C77F8A6B26` |
| `residual_requant_accel.zip` | 134535 | `EB57ABB8EDF8633FF80624E5580465D45F0755F415CD47DDB913863C9AFFA4F8` |
| `rmsnorm_accel.zip` | 166243 | `5BB3283490AA9DE90CAC19B3E7AB0F1025788988E79B2C235A7CC65CFF58AF86` |
| `rope_accel.zip` | 136656 | `9E1368976F70213C44FB6CBC2F4C461670B09B0A1168F695FC1EE4469A15379C` |
| `softmax_accel.zip` | 119618 | `998620D9A5AAADFA3103F117EC97821D48B6DC07C82279E4C05293FF23B271E8` |
| `swiglu_accel.zip` | 138932 | `B42CB3DFDF2125D68BB66C59136C404D102784FBF4A9C9BB2BDD96AE319E9A8C` |

Every archive was checked to contain an IP-XACT `component.xml`.

## Interpretation

- `II=1` means the arithmetic pipeline accepts one logical element (or one
  packed RoPE pair) per clock once full. AXI stalls can reduce observed DDR
  throughput.
- HLS Fmax is an operator-level estimate, not proof that a full XDMA, dual-MIG,
  multi-IP Vivado design meets timing. Final acceptance still requires routed
  WNS/WHS reports.
- RMSNorm and softmax each contain one runtime integer divider outside the main
  element pipeline. It runs once per vector, not once per element.
- The current natural-width AXI ports favor correctness and arbitrary tails.
  A later packed-128 variant can trade a stricter padded-length contract for
  higher DDR efficiency without changing the numerical kernels.

