# Verified project checkpoint - 2026-07-30

## Checkpoint name

`de1soc_yolov5_display_vga25_user1cnt9_generated_tests`

## Saved archive

```text
checkpoints/de1soc_yolov5_display_vga25_user1cnt9_20260730.zip
SHA256 D8636CDA36D62C39D66777E8AC9B5524CA339750C0DCD44997FAD169DD86B99F
Size   22,878,905 bytes
```

The archive contains the project RTL, Platform Designer and Quartus source,
HPS handoff, ARM sources and verified binaries, model files, build/deployment
scripts, generated test images, and hardware framebuffer results. Tool
environments, upstream repositories, and transient logs are intentionally
excluded.

## Functional state

- YOLOv5n INT8 inference completes on ARM + FPGA NPU.
- VGA output is 640x480 at a 25 MHz pixel clock.
- HPS user1 software divider is gated to counter 9.
- DDR, bridge, NPU, GPU, display and framebuffer readback pass.
- Three generated images passed physical FPGA inference/display tests with
  6, 3 and 7 detections.
- The last deployed image is `test_03_park_objects`.
- Deployment is volatile JTAG only; no SD/MMC or flash is used.

## Rebuild sequence

```powershell
Set-Location E:\FPGA_Projects\de1soc_yolov5_display

& .\scripts\regen_yolov5_display_system.ps1
& .\scripts\compile_yolov5_display.ps1
& .\scripts\generate_ddr_init_handoff.ps1
wsl bash /mnt/e/FPGA_Projects/de1soc_yolov5_display/scripts/build_ddr_init.sh
& .\scripts\build_runtime.ps1
& .\scripts\run_dma_rtl_test.ps1
& .\scripts\run_vga_clock_rtl_test.ps1
& .\scripts\remote_deploy_and_run.ps1
```

## Generated-image regression

```powershell
& .\scripts\prepare_generated_test_models.ps1
& .\scripts\deploy_generated_test_models.ps1
```

Expected final gate:

```text
ALL_GENERATED_IMAGE_HARDWARE_TESTS_PASS
```

## Authoritative records

- Architecture: `docs/ARCHITECTURE.md`
- Hardware validation: `docs/HARDWARE_VALIDATION_20260730.md`
- Main handoff: `README.md`
- Deployment evidence:
  `artifacts/generated_tests_deploy_stdout.log` and
  `artifacts/generated_tests_deploy_stderr.log`
- Framebuffer evidence: `artifacts/generated_test_results`
