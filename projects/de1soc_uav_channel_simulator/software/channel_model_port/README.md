# Channel model port

This directory is the clean DE1-SoC port boundary for the algorithm implemented
by the original Vitis `uavground.c`.

The port must preserve:

- configuration meaning and order;
- random-stream consumption order;
- normal and duct cluster state-update order;
- H/D row stride and path ordering;
- CORDIC phase convention and Q format;
- Ricean combination and normalization order.

`uavground_port.c` is the first `CHANNEL_MODEL_SOURCE_ARM` implementation. It
is a mechanically derived port of the frozen Vitis source and currently uses
the DE1-SoC compatibility layer to execute the original CORDIC DMA calls.
Both the original fixed random tables and the board-generated test streams
pass the native 41x80 finite-output gate. The standalone ARM image and the
permanent NEON/softfp runtime both pass on the physical DE1-SoC.

The runtime now clears the model-only BSS per job, initializes deterministic
random-process inputs, executes this port, validates and compacts H/D strictly
as pairs, and atomically commits H/D plus cluster-scene output to DDR and the
PL snapshot store. UDP metadata then reports `model_generated=1`.

The next boundary is acceleration, not behavioral replacement: profile and
replace the expensive loops with PL kernels while retaining this C port as
the transaction-level reference and preserving its ABI and consumption order.
