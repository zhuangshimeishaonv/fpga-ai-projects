[CmdletBinding()]
param(
    [string]$QuartusRoot = $env:DOOMGPU_QUARTUS_ROOT,
    [string]$Nios2EdsRoot = $env:DOOMGPU_NIOS2EDS_ROOT,
    [string]$GitUsrBin = $env:DOOMGPU_GIT_USR_BIN,
    [string]$SeedQsys,
    [string]$BuildDir
)

$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

if ([string]::IsNullOrWhiteSpace($QuartusRoot)) {
    throw 'QuartusRoot or DOOMGPU_QUARTUS_ROOT is required.'
}
$QuartusRoot = (Resolve-Path -LiteralPath $QuartusRoot).Path

if ([string]::IsNullOrWhiteSpace($Nios2EdsRoot)) {
    $Nios2EdsRoot = Join-Path (Split-Path $QuartusRoot -Parent) 'nios2eds'
}
$Nios2EdsRoot = (Resolve-Path -LiteralPath $Nios2EdsRoot).Path

if ([string]::IsNullOrWhiteSpace($GitUsrBin)) {
    $GitUsrBin = 'C:\Program Files\Git\usr\bin'
}
$GitUsrBin = (Resolve-Path -LiteralPath $GitUsrBin).Path

if ([string]::IsNullOrWhiteSpace($SeedQsys)) {
    $SeedQsys = Join-Path $projectRoot `
        '..\quartus_hps_capability_test\revH_GHRD_full\Demonstrations\SOC_FPGA\de1_soc_GHRD\soc_system.qsys'
}
$SeedQsys = (Resolve-Path -LiteralPath $SeedQsys).Path

if ([string]::IsNullOrWhiteSpace($BuildDir)) {
    $BuildDir = Join-Path $projectRoot 'build\platform_production'
}
New-Item -ItemType Directory -Force -Path $BuildDir | Out-Null
$BuildDir = (Resolve-Path -LiteralPath $BuildDir).Path

$quartusSh = Join-Path $QuartusRoot 'bin64\quartus_sh.exe'
$qsysScript = Join-Path $QuartusRoot 'sopc_builder\bin\qsys-script.exe'
$qsysGenerate = Join-Path $QuartusRoot 'sopc_builder\bin\qsys-generate.exe'
$componentSearch = Join-Path $projectRoot 'platform\ip\**\*'
$systemScript = Join-Path $projectRoot 'platform\create_soc_system.tcl'
$shellWrapper = Join-Path $projectRoot 'scripts\nios2_git_command_shell.bat'
$ipRoot = Join-Path (Split-Path $QuartusRoot -Parent) 'ip'

foreach ($required in @(
    $quartusSh, $qsysScript, $qsysGenerate, $systemScript,
    $shellWrapper, $ipRoot
)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Required platform-build input was not found: $required"
    }
}

function ConvertTo-QsysPath([string]$Path) {
    return $Path.Replace('\', '/')
}

function Assert-Junction([string]$LinkPath, [string]$TargetPath) {
    if (Test-Path -LiteralPath $LinkPath) {
        $linkItem = Get-Item -LiteralPath $LinkPath -Force
        if ($linkItem.LinkType -ne 'Junction' -or
            $null -eq $linkItem.Target) {
            throw "Existing overlay path is not a junction: $LinkPath"
        }
        $resolvedLink = (Resolve-Path -LiteralPath `
            ([string]$linkItem.Target[0])).Path
        $resolvedTarget = (Resolve-Path -LiteralPath $TargetPath).Path
        if ($resolvedLink -ne $resolvedTarget) {
            throw "Existing overlay path has the wrong target: $LinkPath -> $resolvedLink"
        }
        return
    }
    New-Item -ItemType Junction -Path $LinkPath -Target $TargetPath |
        Out-Null
}

function Invoke-QsysStage(
    [string]$Name,
    [string]$Executable,
    [string[]]$NativeArguments,
    [string]$LogPath,
    [string]$RequiredMarker
) {
    Write-Host "$Name argument_count=$($NativeArguments.Count): $($NativeArguments -join ' ')"
    # Qsys writes normal Info lines to stderr.  Under the script-wide Stop
    # policy PowerShell 5.1 converts the first such line into a terminating
    # NativeCommandError, before we can inspect the real process exit code.
    $savedErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = @(& $Executable @NativeArguments 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $savedErrorActionPreference
    }
    $output | ForEach-Object { Write-Host $_ }
    $output | Set-Content -LiteralPath $LogPath -Encoding UTF8
    $text = $output -join "`n"

    if ($exitCode -ne 0) {
        throw "$Name failed with exit code $exitCode. See $LogPath"
    }
    # qsys-script can exit zero after a Tcl command error, so the transcript
    # is an independent gate rather than relying only on the process status.
    if ($text -match '(?im)^.*\bError:') {
        throw "$Name emitted an Error diagnostic. See $LogPath"
    }
    if (-not [string]::IsNullOrWhiteSpace($RequiredMarker) -and
        $text -notmatch [regex]::Escape($RequiredMarker)) {
        throw "$Name did not emit the required marker $RequiredMarker."
    }
}

$versionOutput = @(& $quartusSh --version 2>&1)
if ($LASTEXITCODE -ne 0 -or
    (($versionOutput -join "`n") -notmatch 'Version 25\.1std\.0 Build 1129')) {
    throw 'This reproducible handoff is pinned to Quartus Prime Lite 25.1std.0 Build 1129.'
}
$versionOutput | ForEach-Object { Write-Host $_ }

$seedHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $SeedQsys).Hash
$workingQsys = Join-Path $BuildDir 'soc_system.qsys'
Copy-Item -LiteralPath $SeedQsys -Destination $workingQsys -Force

$overlayRoot = Join-Path $BuildDir 'qsys_tool_overlay'
New-Item -ItemType Directory -Force -Path $overlayRoot | Out-Null
$overlayQuartus = Join-Path $overlayRoot 'quartus'
$overlayIp = Join-Path $overlayRoot 'ip'
$overlayNios = Join-Path $overlayRoot 'nios2eds'
Assert-Junction $overlayQuartus $QuartusRoot
Assert-Junction $overlayIp $ipRoot
New-Item -ItemType Directory -Force -Path $overlayNios | Out-Null
Copy-Item -LiteralPath $shellWrapper `
    -Destination (Join-Path $overlayNios 'Nios II Command Shell.bat') `
    -Force

$savedEnvironment = @{}
foreach ($name in @(
    'QUARTUS_ROOTDIR_OVERRIDE',
    'DOOMGPU_NIOS2EDS_ROOT',
    'DOOMGPU_QUARTUS_ROOT',
    'DOOMGPU_GIT_USR_BIN'
)) {
    $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable(
        $name, 'Process')
}

try {
    $env:QUARTUS_ROOTDIR_OVERRIDE = $overlayQuartus
    $env:DOOMGPU_NIOS2EDS_ROOT = $Nios2EdsRoot
    $env:DOOMGPU_QUARTUS_ROOT = $QuartusRoot
    $env:DOOMGPU_GIT_USR_BIN = $GitUsrBin

    $searchArgument = '--search-path=' +
        (ConvertTo-QsysPath $componentSearch) + ',$'
    # Parenthesize each concatenation.  Without the parentheses, PowerShell's
    # comma/plus precedence creates one nested Object[]; native splatting then
    # passes the entire Qsys command line as a single argument.
    [string[]]$createArguments = @(
        ('--system-file=' + (ConvertTo-QsysPath $workingQsys))
        $searchArgument
        ('--script=' + (ConvertTo-QsysPath $systemScript))
    )

    Push-Location $BuildDir
    try {
        Invoke-QsysStage `
            -Name 'Platform Designer system creation' `
            -Executable $qsysScript `
            -NativeArguments $createArguments `
            -LogPath (Join-Path $BuildDir 'qsys_create.log') `
            -RequiredMarker 'DOOMGPU_QSYS_CREATE_PASS'
    } finally {
        Pop-Location
    }

    $generatedDir = Join-Path $BuildDir 'generated'
    New-Item -ItemType Directory -Force -Path $generatedDir | Out-Null
    [string[]]$generateArguments = @(
        (ConvertTo-QsysPath $workingQsys),
        '--synthesis=VERILOG',
        ('--output-directory=' + (ConvertTo-QsysPath $generatedDir)),
        $searchArgument,
        '--part=5CSEMA5F31C6'
    )
    Invoke-QsysStage `
        -Name 'Platform Designer synthesis generation' `
        -Executable $qsysGenerate `
        -NativeArguments $generateArguments `
        -LogPath (Join-Path $BuildDir 'qsys_generate.log') `
        -RequiredMarker ''

    $qip = Join-Path $generatedDir 'synthesis\soc_system.qip'
    # qsys-generate 25.1 places the synthesis tree below the requested output
    # directory, but writes the system metadata beside the source .qsys.
    $sopcinfo = Join-Path $BuildDir 'soc_system.sopcinfo'
    $acRom = Get-ChildItem -LiteralPath $generatedDir -Recurse -File `
        -Filter 'hps_AC_ROM.hex' | Select-Object -First 1
    foreach ($artifact in @($workingQsys, $qip, $sopcinfo)) {
        if (-not (Test-Path -LiteralPath $artifact)) {
            throw "Expected Platform Designer artifact was not generated: $artifact"
        }
    }
    if ($null -eq $acRom -or $acRom.Length -le 0) {
        throw 'The HPS DDR calibration ROM was not generated.'
    }

    $manifest = [ordered]@{
        generated_at = (Get-Date).ToString('o')
        tool = ($versionOutput -join ' ')
        device = '5CSEMA5F31C6'
        seed_qsys = $SeedQsys
        seed_sha256 = $seedHash
        system_qsys = $workingQsys
        system_sha256 = (Get-FileHash -Algorithm SHA256 `
            -LiteralPath $workingQsys).Hash
        qip = $qip
        qip_sha256 = (Get-FileHash -Algorithm SHA256 `
            -LiteralPath $qip).Hash
        sopcinfo = $sopcinfo
        sopcinfo_sha256 = (Get-FileHash -Algorithm SHA256 `
            -LiteralPath $sopcinfo).Hash
        hps_ac_rom = $acRom.FullName
        hps_ac_rom_sha256 = (Get-FileHash -Algorithm SHA256 `
            -LiteralPath $acRom.FullName).Hash
        csr_hps_physical = '0xFF230000'
        sysid_hps_physical = '0xFF210000'
        irq_gic_spi = 72
        main_cpu = 'Cyclone V hard Cortex-A9 MPCore'
        nios_runtime_cpu = $false
    }
    $manifest | ConvertTo-Json -Depth 4 |
        Set-Content -LiteralPath (Join-Path $BuildDir 'platform_manifest.json') `
            -Encoding UTF8

    $successMessage = ("DOOMGPU_PLATFORM_BUILD_PASS qsys={0} qip={1} " +
        "sopcinfo={2} hps_ac_rom={3}") -f `
        $workingQsys, $qip, $sopcinfo, $acRom.FullName
    Write-Host $successMessage
} finally {
    foreach ($name in $savedEnvironment.Keys) {
        $value = $savedEnvironment[$name]
        if ($null -eq $value) {
            Remove-Item -LiteralPath ("Env:" + $name) -ErrorAction SilentlyContinue
        } else {
            [Environment]::SetEnvironmentVariable($name, $value, 'Process')
        }
    }
}
