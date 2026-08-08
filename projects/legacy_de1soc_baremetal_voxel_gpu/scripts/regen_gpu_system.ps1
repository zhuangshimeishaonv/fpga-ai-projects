# Regenerate gpu_system.qsys from scripts/create_gpu_system.tcl and then
# generate synthesis HDL.  Uses the mandatory recursive custom-IP search
# path (manual 10.2 / ERR-031): omitting it silently produces an HPS-only
# system.
$ErrorActionPreference = 'Stop'
$root = 'C:/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu'
$qsysScript = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-script.exe'
$qsysGenerate = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-generate.exe'
$search = "$root/hardware/ip/**/*,`$"
$qsys = "$root/hardware/gpu_system/gpu_system.qsys"
$out = "$root/hardware/gpu_system/generated/synthesis"

& $qsysScript --search-path=$search --script="$root/scripts/create_gpu_system.tcl"
if ($LASTEXITCODE -ne 0) { throw "qsys-script failed: $LASTEXITCODE" }

# Content gate: required instances/connections (ERR-031 prevention).
$xml = Get-Content -LiteralPath $qsys -Raw
foreach ($needle in @(
    'gpu',
    'h2f_lw_axi_master',
    'f2h_sdram0_data',
    '<parameter name="EMAC1_Mode" value="RGMII"',
    '<parameter name="EMAC1_PinMuxing" value="HPS I/O Set 0"',
    '<parameter name="desired_emac1_clk_mhz" value="250.0"',
    '<interface name="hps_io" internal="hps.hps_io"')) {
    if ($xml -notmatch [regex]::Escape($needle)) {
        throw "Qsys content gate failed: missing $needle"
    }
}
"QSYS_CONTENT_GATE_PASS"

& $qsysGenerate $qsys --search-path=$search --family='Cyclone V' `
    --part=5CSEMA5F31C6 --synthesis=VERILOG --output-directory=$out
if ($LASTEXITCODE -ne 0) { throw "qsys-generate failed: $LASTEXITCODE" }
"QSYS_GENERATE_DONE"
