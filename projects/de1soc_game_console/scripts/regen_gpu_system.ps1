# Regenerate gpu_system.qsys from scripts/create_gpu_system.tcl and then
# generate synthesis HDL.  Uses the mandatory recursive custom-IP search
# path (manual 10.2 / ERR-031): omitting it silently produces an HPS-only
# system.
$ErrorActionPreference = 'Stop'
$root = 'E:/FPGA_Projects/de1soc_game_console'
$qsysScript = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-script.exe'
$qsysGenerate = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-generate.exe'
$search = "$root/hardware/ip/**/*,`$"
$qsys = "$root/hardware/gpu_system/gpu_system.qsys"
# qsys-generate creates its own synthesis/ child.  Point it at generated/,
# which is also the root expected by gpu_bridge_gate.qsf.  Passing the
# synthesis/ child here creates generated/synthesis/synthesis and silently
# leaves Quartus compiling stale HDL.
$out = "$root/hardware/gpu_system/generated"

& $qsysScript --search-path=$search --script="$root/scripts/create_gpu_system.tcl"
if ($LASTEXITCODE -ne 0) { throw "qsys-script failed: $LASTEXITCODE" }

# Content gate: required instances/connections (ERR-031 prevention).
$xml = Get-Content -LiteralPath $qsys -Raw
foreach ($needle in @(
    'gpu',
    'h2f_lw_axi_master',
    'f2h_sdram0_data',
    '<parameter name="RASTER_WIDTH" value="320"',
    '<parameter name="RASTER_HEIGHT" value="240"',
    '<parameter name="EMAC1_Mode" value="RGMII"',
    '<parameter name="EMAC1_PinMuxing" value="HPS I/O Set 0"',
    '<parameter name="desired_emac1_clk_mhz" value="250.0"',
    '<parameter name="USB1_Mode" value="SDR"',
    '<parameter name="USB1_PinMuxing" value="HPS I/O Set 0"',
    '<parameter name="desired_usb_mp_clk_mhz" value="200.0"',
    '<interface name="hps_io" internal="hps.hps_io"')) {
    if ($xml -notmatch [regex]::Escape($needle)) {
        throw "Qsys content gate failed: missing $needle"
    }
}
"QSYS_CONTENT_GATE_PASS"

& $qsysGenerate $qsys --search-path=$search --family='Cyclone V' `
    --part=5CSEMA5F31C6 --synthesis=VERILOG --output-directory=$out
if ($LASTEXITCODE -ne 0) { throw "qsys-generate failed: $LASTEXITCODE" }

# Source-identity gate: prove that the files consumed by the QIP are the
# active custom-component RTL, not a stale Platform Designer copy.
foreach ($name in @(
    'voxel_gpu_shell.sv',
    'voxel_command_processor.sv',
    'voxel_raster_core.sv',
    'voxel_pixel_shader.sv',
    'voxel_texture_rom.sv',
    'voxel_vga_scanout.sv',
    'voxel_input_controller.sv',
    'voxel_tile_flusher.sv',
    'voxel_ddr_arbiter.sv')) {
    $source = "$root/hardware/rtl/$name"
    $generated = "$out/synthesis/submodules/$name"
    if (-not (Test-Path -LiteralPath $generated)) {
        throw "Qsys source-identity gate failed: missing $generated"
    }
    $sourceHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
    $generatedHash = (Get-FileHash -LiteralPath $generated -Algorithm SHA256).Hash
    if ($sourceHash -ne $generatedHash) {
        throw "Qsys source-identity gate failed: stale generated copy of $name"
    }
}
"QSYS_SOURCE_IDENTITY_GATE_PASS"
"QSYS_GENERATE_DONE"
