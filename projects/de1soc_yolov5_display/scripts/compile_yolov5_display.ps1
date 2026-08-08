$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$quartus = 'E:\intelFPGA_lite\25.1\quartus\bin64\quartus_sh.exe'
$projectDir = Join-Path $root 'hardware\quartus'
$log = Join-Path $root 'artifacts\quartus_compile.log'

Push-Location $projectDir
try {
    & $quartus --flow compile yolov5_display 2>&1 | Tee-Object -FilePath $log
    if ($LASTEXITCODE -ne 0) {
        throw "Quartus compile failed: $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$flow = Join-Path $projectDir 'output_files\yolov5_display.flow.rpt'
$fit = Join-Path $projectDir 'output_files\yolov5_display.fit.rpt'
$sta = Join-Path $projectDir 'output_files\yolov5_display.sta.rpt'
$sof = Join-Path $projectDir 'output_files\yolov5_display.sof'
foreach ($path in @($flow, $fit, $sta, $sof)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Missing expected Quartus artifact: $path"
    }
}
$flowText = Get-Content -LiteralPath $flow -Raw
if ($flowText -notmatch 'Flow Status\s*;\s*Successful') {
    throw 'Quartus flow report does not contain a successful Flow Status'
}

$staSummary = Join-Path $projectDir 'output_files\yolov5_display.sta.summary'
$staText = Get-Content -LiteralPath $staSummary -Raw
$setupSlacks = [regex]::Matches(
    $staText,
    "(?ms)Type\s*:\s*.*?Setup\s+'[^']+'.*?Slack\s*:\s*(-?\d+(?:\.\d+)?)"
)
if ($setupSlacks.Count -eq 0) {
    throw 'No setup slack values were found in the TimeQuest summary'
}
$worstSetupSlack = ($setupSlacks | ForEach-Object {
    [double]$_.Groups[1].Value
} | Measure-Object -Minimum).Minimum
if ($worstSetupSlack -lt 0.0) {
    throw "Timing closure failed: worst setup slack is $worstSetupSlack ns"
}
"QUARTUS_COMPILE_PASS"
Get-FileHash -LiteralPath $sof -Algorithm SHA256
