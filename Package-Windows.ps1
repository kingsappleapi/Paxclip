param(
    [string]$OutputDirectory = "",
    [string]$ScratchDirectory = "",
    [string]$InnoSetupCompiler = "",
    [switch]$PreserveBuildStamp
)

$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($ScratchDirectory)) {
    $ScratchDirectory = if (![string]::IsNullOrWhiteSpace($env:CLIPMAN_TEMP_ROOT)) {
        $env:CLIPMAN_TEMP_ROOT
    } else {
        Join-Path ([IO.Path]::GetTempPath()) 'Paxclip'
    }
}
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path $projectRoot 'dist\windows'
}

if ([string]::IsNullOrWhiteSpace($InnoSetupCompiler)) {
    $candidates = @(
        (Get-Command ISCC.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source),
        (Join-Path $env:LOCALAPPDATA 'PaxclipBuildTools\InnoSetup6\ISCC.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
        (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
    $InnoSetupCompiler = $candidates | Select-Object -First 1
}
if ([string]::IsNullOrWhiteSpace($InnoSetupCompiler) -or !(Test-Path -LiteralPath $InnoSetupCompiler)) {
    throw 'ISCC.exe (Inno Setup 6) was not found. Install Inno Setup 6 or pass -InnoSetupCompiler.'
}

$assemblyInfo = Join-Path $projectRoot 'src\AssemblyInfo.cs'
$assemblyText = Get-Content -LiteralPath $assemblyInfo -Raw
$versionMatch = [regex]::Match($assemblyText, 'AssemblyInformationalVersion\("(?<version>[^"+]+)')
if (!$versionMatch.Success) {
    throw "Could not read AssemblyInformationalVersion from $assemblyInfo"
}
$version = $versionMatch.Groups['version'].Value

$workRoot = Join-Path $ScratchDirectory ('Windows-build-' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $workRoot 'Paxclip'
New-Item -ItemType Directory -Force -Path $stage, $OutputDirectory | Out-Null

try {
    $exePath = Join-Path $stage 'clipman.exe'
    $buildArgs = @{
        OutputPath = $exePath
        DesktopOnly = $true
    }
    if ($PreserveBuildStamp) {
        $buildArgs.PreserveBuildStamp = $true
    }
    & (Join-Path $projectRoot 'Build.ps1') @buildArgs

    $actualVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($exePath).ProductVersion
    if ($actualVersion -ne $version) {
        throw "Built product version '$actualVersion' does not match '$version'."
    }
    foreach ($required in @('clipman.exe', 'Manual.html', 'LICENSE.txt', 'sqlite3.dll', 'sounds', 'locales')) {
        if (!(Test-Path -LiteralPath (Join-Path $stage $required))) {
            throw "Required release item is missing from stage: $required"
        }
    }

    $issPath = Join-Path $projectRoot 'installer\Paxclip.iss'
    $normalizedOutput = [IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
    $normalizedStage = [IO.Path]::GetFullPath($stage).TrimEnd('\')
    & $InnoSetupCompiler "/DMyAppVersion=$version" "/DMyAppStage=$normalizedStage" "/DMyOutputDir=$normalizedOutput" $issPath
    if ($LASTEXITCODE -ne 0) {
        throw "Inno Setup compilation failed with exit code $LASTEXITCODE."
    }

    $setupPath = Join-Path $normalizedOutput "Paxclip-Windows-Setup-$version-unsigned.exe"
    if (!(Test-Path -LiteralPath $setupPath)) {
        throw "Expected installer not found: $setupPath"
    }
    $setupItem = Get-Item -LiteralPath $setupPath
    $hash = (Get-FileHash -LiteralPath $setupPath -Algorithm SHA256).Hash
    Write-Host "Packaged $setupPath"
    Write-Host ("Size: {0} bytes" -f $setupItem.Length)
    Write-Host "SHA256: $hash"
}
finally {
    if (Test-Path -LiteralPath $workRoot) {
        Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}