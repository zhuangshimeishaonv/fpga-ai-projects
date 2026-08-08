$ErrorActionPreference = 'SilentlyContinue'
$patterns = @('*.sof', '*.rbf', 'quartus_manifest.json',
    'platform_manifest.json', '*.summary', 'quartus_compile_console.log')
Get-ChildItem 'D:\CodexBuild\de1soc_doom' -Recurse -Include $patterns |
    Where-Object { -not $_.PSIsContainer } |
    ForEach-Object {
        $hash = ''
        if ($_.Extension -in @('.sof', '.rbf')) {
            $hash = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.Substring(0, 16)
        }
        '{0} {1} {2} {3}' -f $_.Length, $hash,
            $_.LastWriteTime.ToString('s'), $_.FullName
    }
