param(
    [string]$GeneratedTop = (Join-Path (Split-Path -Parent $PSScriptRoot) `
        'hardware\channel_system\generated\synthesis\channel_system.v')
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $GeneratedTop)) {
    throw "Missing generated Platform Designer top: $GeneratedTop"
}

$text = Get-Content -LiteralPath $GeneratedTop -Raw
if ($text -match '\.reset_n\s*\(\s*~rst_controller_reset_out_reset\s*\).*channel_pll' -or
    $text -match 'channel_pll.*\.reset_n\s*\(\s*~rst_controller_reset_out_reset\s*\)') {
    throw 'PLL is driven by the reset controller that depends on its output clock.'
}
if ($text -notmatch '\.clk\s*\(\s*channel_pll_clock_out_clk\s*\)') {
    throw 'Expected 200 MHz reset-controller clock was not generated.'
}
if ($text -notmatch '\.reset_in0\s*\(\s*~hps_h2f_reset_reset\s*\)') {
    throw 'Expected HPS reset source was not generated.'
}

'CHANNEL_RESET_TOPOLOGY_PASS pll_has_no_circular_reset=1'
