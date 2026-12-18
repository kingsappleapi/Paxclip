<#
验证 Android 端的 file-transfer/3 协议内核（纯 Kotlin，不依赖 Android SDK）。

为什么需要这个脚本：本机没有 Android SDK，`./gradlew test` 无法运行，但内核只用到 java.io 与 JCA，
因此可以用 Gradle 自带的 Kotlin 编译器离线编译，并用 JUnit 直接跑共享向量。这样「Kotlin 端和
Windows 端对同一份向量得出同一结论」是真实跑出来的，而不是声称的。

用法：
    powershell -NoProfile -ExecutionPolicy Bypass -File ClipmanAndroid/verify-filetransfer-kernel.ps1
输出：全部通过时退出码 0；任何一项失败时退出码 1。
#>
$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$moduleRoot = Join-Path $repositoryRoot 'ClipmanAndroid'

function Find-GradleLib {
    $roots = @(
        (Join-Path $env:USERPROFILE '.gradle\wrapper\dists'),
        (Join-Path $env:LOCALAPPDATA 'Programs')
    )
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $found = Get-ChildItem -LiteralPath $root -Recurse -Directory -Filter 'lib' -ErrorAction SilentlyContinue |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'kotlin-compiler-embeddable-1.9.24.jar') } |
            Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

$lib = Find-GradleLib
if (-not $lib) {
    throw 'Could not find the Kotlin compiler that ships with Gradle 8.10.2. Open Android Studio once so the wrapper is downloaded.'
}

$kotlinStdlib = Join-Path $lib 'kotlin-stdlib-1.9.24.jar'
$junit = Join-Path $lib 'junit-4.13.2.jar'
$hamcrest = Get-ChildItem -LiteralPath $lib -Filter 'hamcrest-core*.jar' | Select-Object -First 1
if (-not (Test-Path -LiteralPath $kotlinStdlib) -or -not (Test-Path -LiteralPath $junit) -or -not $hamcrest) {
    throw "The Kotlin or JUnit jars are missing from $lib"
}

$java = $null
if ($env:JAVA_HOME) {
    $candidate = Join-Path $env:JAVA_HOME 'bin\java.exe'
    if (Test-Path -LiteralPath $candidate) { $java = $candidate }
}
if (-not $java) {
    # A JDK may live on any drive, so look in each Program Files root for a jdk-* folder.
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, 'C:\Program Files', 'D:\Program Files',
        'E:\Program Files', 'F:\Program Files') | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
    foreach ($root in $roots) {
        # A JDK sits either directly in Program Files or one level down, as in "...\Java\jdk-21".
        $parents = @($root, (Join-Path $root 'Java'), (Join-Path $root 'Eclipse Adoptium')) |
            Where-Object { Test-Path -LiteralPath $_ }
        foreach ($parent in $parents) {
            $jdk = Get-ChildItem -LiteralPath $parent -Directory -Filter 'jdk*' -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending | Select-Object -First 1
            if (-not $jdk) { continue }
            $candidate = Join-Path $jdk.FullName 'bin\java.exe'
            if (Test-Path -LiteralPath $candidate) {
                $java = $candidate
                break
            }
        }
        if ($java) { break }
    }
}
if (-not $java) { throw 'A JDK is required to compile the Kotlin kernel.' }

$output = Join-Path ([IO.Path]::GetTempPath()) ('PaxclipKotlinKernel-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $output | Out-Null

try {
    # Only the files that need nothing but java.io and JCA: the android/ sub-folder talks to the
    # platform (keystore, FileProvider, Compose) and cannot be compiled without an Android SDK.
    $kernelNames = @(
        'FileTransferJson.kt', 'FileTransferProtocol.kt', 'FileTransferFilter.kt', 'FileTransferMeta.kt',
        'FileTransferLocalNetworkPolicy.kt',
        'FileTransferCrypto.kt', 'FileTransferCache.kt',
        'FileTransferTrustStore.kt', 'FileTransferInboxStore.kt',
        'FileTransferFrames.kt', 'FileTransferManifest.kt', 'FileTransferDns.kt',
        'FileTransferOutboxStore.kt', 'FileTransferClipAnnouncer.kt', 'FileTransferPullServer.kt'
    )
    $kernelDirectory = Join-Path $moduleRoot 'app\src\main\java\me\onj\clipman\filetransfer'
    $sources = $kernelNames | ForEach-Object { Join-Path $kernelDirectory $_ } | Where-Object {
        Test-Path -LiteralPath $_
    }
    # Kernel classes format user-facing messages through Localization, which is also pure Kotlin
    # (java.util.Locale only), so the offline compile needs it and its generated catalog as well.
    $sharedSourceDirectory = Join-Path $moduleRoot 'app\src\main\java\me\onj\clipman'
    foreach ($sharedName in @('Localization.kt', 'LocalizationCatalog.kt')) {
        $sharedPath = Join-Path $sharedSourceDirectory $sharedName
        if (-not (Test-Path -LiteralPath $sharedPath)) { throw "The kernel depends on $sharedName, but it is missing from $sharedSourceDirectory" }
        $sources += $sharedPath
    }
    $sources += Get-ChildItem -LiteralPath (Join-Path $moduleRoot 'app\src\test\java\me\onj\clipman\filetransfer') -Filter '*.kt' |
        ForEach-Object { $_.FullName }

    $classpath = "$kotlinStdlib;$junit;$($hamcrest.FullName)"
    $compilerArguments = @(
        '-cp', (Join-Path $lib '*'),
        'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler'
    ) + $sources + @(
        '-d', $output,
        '-no-stdlib', '-no-reflect',
        '-classpath', $classpath
    )

    & $java @compilerArguments
    if ($LASTEXITCODE -ne 0) { throw "The Kotlin kernel did not compile (exit $LASTEXITCODE)." }

    $env:CLIPMAN_REPO_ROOT = $repositoryRoot
    $runClasspath = "$output;$classpath"
    & $java -cp $runClasspath org.junit.runner.JUnitCore `
        me.onj.clipman.filetransfer.FileTransferContractTest `
        me.onj.clipman.filetransfer.FileTransferCacheTest `
        me.onj.clipman.filetransfer.FileTransferInboxStoreTest `
        me.onj.clipman.filetransfer.FileTransferOutboxStoreTest `
        me.onj.clipman.filetransfer.FileTransferPullServerTest `
        me.onj.clipman.filetransfer.FileTransferLocalNetworkPolicyTest
    if ($LASTEXITCODE -ne 0) { throw "The Kotlin kernel tests failed (exit $LASTEXITCODE)." }

    Write-Output 'Android file-transfer kernel: all shared vectors and cache rules passed.'
}
finally {
    if (Test-Path -LiteralPath $output) { Remove-Item -LiteralPath $output -Recurse -Force }
}