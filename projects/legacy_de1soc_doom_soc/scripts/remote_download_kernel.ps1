$ErrorActionPreference = 'Stop'
$output = 'C:\FPGA\remote_quartus\incoming\linux-socfpga-507abb4.tar.gz'
$stdout = 'C:\FPGA\remote_quartus\incoming\linux-socfpga-507abb4.out.log'
$stderr = 'C:\FPGA\remote_quartus\incoming\linux-socfpga-507abb4.err.log'
$pidFile = 'C:\FPGA\remote_quartus\incoming\linux-socfpga-507abb4.pid'
$url = 'https://codeload.github.com/altera-fpga/linux-socfpga/tar.gz/507abb469931ebf60cc12b48dbd13611c11d2af3'

$process = Start-Process -FilePath 'curl.exe' -WindowStyle Hidden -PassThru `
    -ArgumentList @('-L', '--retry', '10', '--retry-delay', '2',
                    '--retry-all-errors', '-o', $output, $url) `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr
Set-Content -LiteralPath $pidFile -Value $process.Id -Encoding ascii
Write-Output "KERNEL_DOWNLOAD_STARTED pid=$($process.Id)"
