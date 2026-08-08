# DE1-SoC YOLOv5n FPGA NPU + VGA

Cross-project architecture, artifact identity and maintenance rules are indexed
at `E:\FPGA_Projects\FPGA_AI_PROJECTS_INDEX\README.md` (2026-07-31). This is
the canonical end-to-end YOLOv5 + reused-GPU/VGA demonstration.

This independent E-drive project runs a fixed-input, INT8 YOLOv5n inference
pipeline on a DE1-SoC (`5CSEMA5F31C6`) and displays detections over VGA at
640x480.

## Architecture

- ARM Cortex-A9: layer scheduler, im2col, non-convolution operators, YOLO
  decode/NMS, and overlay composition.
- FPGA NPU: 10 output channels x 3 signed INT8 MAC lanes, 30 MAC/cycle,
  128-bit DDR DMA, per-channel quantization, and activation LUT.
- Reused GPU only: DDR RGB565 scanout and VGA output from the earlier console
  project.
- Independent fabric clocks: the NPU and DDR bridge run from HPS user0 at
  80 MHz, while GPU/VGA run from HPS user1 at 100 MHz. The scanout divides
  user1 by four to produce the standard 25 MHz 640x480 pixel clock
  (800x525 totals, 59.52 Hz).
- Model: official YOLOv5 v7.0 `yolov5n.pt`, exported to ONNX and compiled into
  the project's fixed INT8 package.
- Boot policy: volatile JTAG only. The workflow does not read or write SD/MMC
  or flash. A project-owned OCRAM image initializes and calibrates DDR.

## Reproduce

```powershell
& E:\FPGA_Projects\de1soc_yolov5_display\scripts\generate_ddr_init_handoff.ps1
wsl bash /mnt/e/FPGA_Projects/de1soc_yolov5_display/scripts/build_ddr_init.sh
& E:\FPGA_Projects\de1soc_yolov5_display\scripts\build_runtime.ps1
& E:\FPGA_Projects\de1soc_yolov5_display\scripts\remote_deploy_and_run.ps1
```

Expected terminal gates:

```text
JTAG_ONLY_DDR_INIT_PASS
YOLOV5_MODEL_LOAD_VERIFY_PASS
YOLOV5_RUNTIME_LOAD_VERIFY_PASS
YOLOV5_PROGRESS stage=4 layer=84 detections=5 ... error=0x00000000
YOLOV5_FPGA_INFERENCE_DISPLAY_PASS
REMOTE_YOLOV5_DEPLOYMENT_PASS
```

The final hardware framebuffer is saved as
`artifacts/final_frame.rgb565` and converted to
`artifacts/final_frame.png`.

See [hardware validation](docs/HARDWARE_VALIDATION_20260730.md) for the
measured resource, timing, inference, display, and artifact identity results.

Detailed design ownership, clock domains, memory map, data flow, boot flow,
model package format, and modification rules are recorded in
[architecture](docs/ARCHITECTURE.md). The currently verified handoff point is
[checkpoint 2026-07-30](docs/CHECKPOINT_20260730.md).

## Generated-image hardware regression

```powershell
& E:\FPGA_Projects\de1soc_yolov5_display\scripts\prepare_generated_test_models.ps1
& E:\FPGA_Projects\de1soc_yolov5_display\scripts\deploy_generated_test_models.ps1
```

Expected final gate:

```text
ALL_GENERATED_IMAGE_HARDWARE_TESTS_PASS
```
