param(
    [Parameter(Mandatory)][string]$AppDirectory,
    [string]$MakePri
)
$ErrorActionPreference = 'Stop'
$app = (Resolve-Path -LiteralPath $AppDirectory).Path
if (!$MakePri) {
    $MakePri = (Get-Command makepri.exe -ErrorAction SilentlyContinue).Source
    if (!$MakePri) {
        $sdk = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots' -ErrorAction SilentlyContinue).KitsRoot10
        if (!$sdk) { $sdk = Join-Path ([Environment]::GetEnvironmentVariable('ProgramFiles(x86)')) 'Windows Kits/10' }
        $hostArch = if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64') { 'arm64' } else { 'x64' }
        $MakePri = Get-ChildItem (Join-Path $sdk 'bin') -Directory | Where-Object Name -Match '^\d+\.\d+\.\d+\.\d+$' |
            Sort-Object { [version]$_.Name } -Descending | ForEach-Object {
                Join-Path $_.FullName "$hostArch/makepri.exe"
            } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    }
}
if (!$MakePri) { throw 'The Windows SDK MakePri.exe tool is required for the native WinUI bundle.' }
$priFiles = Get-ChildItem -LiteralPath $app -Filter '*.pri' -File | Where-Object Name -ne 'resources.pri'
if (!($priFiles.Name -contains 'Microsoft.UI.Xaml.Controls.pri')) { throw 'The WinUI control resources were not deployed.' }

# The application builds its layout in C++. Merge SDK resources explicitly so
# the unpackaged executable can resolve the native themes at startup.
$work = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "BackupGenius-PRI-$([Guid]::NewGuid())")
$sources = New-Item -ItemType Directory -Path (Join-Path $work.FullName 'input')
$config = Join-Path $work.FullName 'priconfig.xml'
try {
    foreach ($file in $priFiles) { Copy-Item -LiteralPath $file.FullName -Destination $sources.FullName }
    & $MakePri createconfig /cf $config /dq 'zh-CN' /o | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the resource index configuration.' }
    [xml]$settings = Get-Content -LiteralPath $config -Raw
    [void]$settings.DocumentElement.RemoveChild($settings.resources.packaging)
    $settings.Save($config)
    & $MakePri new /pr $sources.FullName /cf $config /in BackupGenius /of (Join-Path $app 'resources.pri') /o | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not build the WinUI application resource index.' }
} finally {
    $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $cleanup = (Resolve-Path -LiteralPath $work.FullName).Path
    if ($cleanup.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase) -and
        (Split-Path $cleanup -Leaf).StartsWith('BackupGenius-PRI-')) {
        Remove-Item -LiteralPath $cleanup -Recurse -Force
    }
}
