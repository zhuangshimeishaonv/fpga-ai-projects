$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$qsysScript = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-script.exe'
$qsysGenerate = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-generate.exe'
$search = "$root/hardware/ip/**/*,`$"
$qsys = "$root/hardware/system/yolov5_display_system.qsys"
$out = "$root/hardware/system/generated"

& $qsysScript --search-path=$search `
    --script="$root/scripts/create_yolov5_display_system.tcl"
if ($LASTEXITCODE -ne 0) {
    throw "qsys-script failed: $LASTEXITCODE"
}

$xml = Get-Content -LiteralPath $qsys -Raw
foreach ($needle in @(
    '<module name="gpu"',
    '<module name="npu"',
    'kind="voxel_gpu_shell"',
    'kind="yolov5_dma_engine"',
    'hps.h2f_lw_axi_master',
    'hps.f2h_sdram0_data',
    'hps.h2f_user1_clock',
    '<parameter name="S2FCLK_USER1CLK_Enable" value="true"',
    '<parameter name="S2FCLK_USER1CLK_FREQ" value="100.0"',
    '<parameter name="desired_cfg_clk_mhz" value="80.0"',
    'baseAddress" value="0x00040000"',
    '<parameter name="RASTER_WIDTH" value="320"',
    '<parameter name="RASTER_HEIGHT" value="240"')) {
    if ($xml -notmatch [regex]::Escape($needle)) {
        throw "Qsys content gate failed: missing $needle"
    }
}
"QSYS_CONTENT_GATE_PASS"

& $qsysGenerate $qsys --search-path=$search --family='Cyclone V' `
    --part=5CSEMA5F31C6 --synthesis=VERILOG --output-directory=$out
if ($LASTEXITCODE -ne 0) {
    throw "qsys-generate failed: $LASTEXITCODE"
}

# The HPS F2SDRAM slave advertises fourteen pending reads.  With the GPU on
# user1_clk, Platform Designer therefore emits a 2048x128 response FIFO.
# Leaving that FIFO on AUTO consumes 26 M10Ks and makes the otherwise valid
# combined GPU+NPU design require 404 of the device's 397 M10Ks.  Add a
# parameterized ramstyle to the generated generic FIFO and select MLAB only
# for this response buffer.  The transform is exact-match gated so a future
# Quartus generator change fails loudly instead of silently losing the fix.
$fifoRtl = "$out/synthesis/submodules/altera_avalon_sc_fifo.v"
$interconnectRtl =
    "$out/synthesis/submodules/yolov5_display_system_mm_interconnect_0.v"
$fifoText = Get-Content -LiteralPath $fifoRtl -Raw
$fifoParameterOld = '    parameter USE_MEMORY_BLOCKS = 1,'
$fifoParameterNew = @'
    parameter USE_MEMORY_BLOCKS = 1,
    parameter RAM_STYLE         = "AUTO",
'@
$fifoMemoryOld = '    reg [PAYLOAD_WIDTH-1 : 0] mem [DEPTH-1 : 0];'
$fifoMemoryNew = @'
    (* ramstyle = RAM_STYLE *)
    reg [PAYLOAD_WIDTH-1 : 0] mem [DEPTH-1 : 0];
'@
if ($fifoText.IndexOf($fifoParameterOld) -lt 0 -or
    $fifoText.IndexOf($fifoMemoryOld) -lt 0) {
    throw 'Generated FIFO MLAB patch gate failed: generator text changed'
}
$fifoText = $fifoText.Replace($fifoParameterOld, $fifoParameterNew)
$fifoText = $fifoText.Replace($fifoMemoryOld, $fifoMemoryNew)
Set-Content -LiteralPath $fifoRtl -Value $fifoText -NoNewline

$interconnectText = Get-Content -LiteralPath $interconnectRtl -Raw
$responseFifoOld = @'
		.FIFO_DEPTH          (2048),
		.CHANNEL_WIDTH       (0),
		.ERROR_WIDTH         (0),
		.USE_PACKETS         (0),
		.USE_FILL_LEVEL      (0),
		.EMPTY_LATENCY       (3),
		.USE_MEMORY_BLOCKS   (1),
'@
$responseFifoNew = @'
		.FIFO_DEPTH          (2048),
		.CHANNEL_WIDTH       (0),
		.ERROR_WIDTH         (0),
		.USE_PACKETS         (0),
		.USE_FILL_LEVEL      (0),
		.EMPTY_LATENCY       (3),
		.USE_MEMORY_BLOCKS   (1),
		.RAM_STYLE           ("MLAB"),
'@
if ($interconnectText.IndexOf($responseFifoOld) -lt 0) {
    throw 'Generated response-FIFO MLAB patch gate failed: instance changed'
}
$interconnectText =
    $interconnectText.Replace($responseFifoOld, $responseFifoNew)
Set-Content -LiteralPath $interconnectRtl -Value $interconnectText -NoNewline
"QSYS_RESPONSE_FIFO_MLAB_PATCH_PASS"

$identityPairs = @(
    @("$root/hardware/ip/yolov5_dma_engine/yolov5_dma_engine.sv",
      "$out/synthesis/submodules/yolov5_dma_engine.sv"),
    @("$root/hardware/rtl/voxel_gpu_shell.sv",
      "$out/synthesis/submodules/voxel_gpu_shell.sv"),
    @("$root/hardware/rtl/voxel_vga_scanout.sv",
      "$out/synthesis/submodules/voxel_vga_scanout.sv")
)
foreach ($pair in $identityPairs) {
    if (-not (Test-Path -LiteralPath $pair[1])) {
        throw "Qsys source-identity gate failed: missing $($pair[1])"
    }
    if ((Get-FileHash -LiteralPath $pair[0] -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath $pair[1] -Algorithm SHA256).Hash) {
        throw "Qsys source-identity gate failed: stale generated copy $($pair[1])"
    }
}
"QSYS_SOURCE_IDENTITY_GATE_PASS"
"QSYS_GENERATE_DONE"
