# RTL lint and synthesis review

## Release checks

- Icarus Verilog was run with `-g2012 -Wall` over the hand-written RTL.
  The complete transcript is stored in `iverilog_wall.log`.
- ModelSim SE compiled and simulated the strict accelerator throughput
  regression for 1,000,000 complex input samples without an error or warning.
- Quartus Analysis & Synthesis completed without an RTL error, multiple-driver
  error, combinational-loop error, or user-RTL undriven output.
- The generated HPS/DDR hard-memory-controller RTL emits Intel-generated
  unused-port, implicit-net, and unused-lane warnings. These are vendor IP
  integration diagnostics rather than hand-written datapath defects.

## Reviewed warnings

- The fixed-point saturation, VGA address, and snapshot-index assignments
  intentionally discard proven upper bits at explicit representation
  boundaries.
- `cfg_coeff_re_reg` and `cfg_coeff_im_reg` are retained for register-map
  compatibility; continuous operation uses the 41-snapshot coefficient store.
- Quartus reports a latch for the shared procedural loop variable `i` in the
  model engine reset block. `i` is a synthesis-time loop iterator and is not a
  functional state element or datapath output; all array elements written by
  those loops are clocked registers with complete reset behavior.
- Icarus reports its known constant-select sensitivity limitation for some
  `always_comb` constructs. The same RTL passes ModelSim simulation and Quartus
  synthesis.

## Gate

Lint is a structural-quality gate. Functional release additionally requires
the deterministic numerical contracts, the 1,000,000-sample no-gap throughput
simulation, and the complete standard-corner TimeQuest gate to pass.
