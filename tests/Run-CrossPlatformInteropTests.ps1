<#
Cross-process Windows C# (.NET Framework 4 / Schannel) <-> Android Kotlin (JCA)
end-to-end interoperability test suite.

Exercises the real production Windows C# protocol classes and real production
Android Kotlin protocol classes over real 127.0.0.1 mutual-TLS TCP connections.
#>
$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) {
    throw "Could not find .NET Framework C# compiler at $csc"
}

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

$gradleLib = Find-GradleLib
if (-not $gradleLib) {
    throw 'Could not find kotlin-compiler-embeddable-1.9.24.jar in Gradle cache.'
}
$kotlinStdlib = Join-Path $gradleLib 'kotlin-stdlib-1.9.24.jar'
if (-not (Test-Path -LiteralPath $kotlinStdlib)) {
    throw "Missing kotlin-stdlib-1.9.24.jar in $gradleLib"
}

$java = $null
foreach ($cand in @(
    $(if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME 'bin\java.exe' }),
    'E:\Program Files\Java\jdk-17\bin\java.exe',
    'C:\Program Files\Java\jdk-17\bin\java.exe'
)) {
    if ($cand -and (Test-Path -LiteralPath $cand)) {
        $java = $cand
        break
    }
}
if (-not $java) {
    $cmd = Get-Command java.exe -ErrorAction SilentlyContinue
    if ($cmd) { $java = $cmd.Source }
}
if (-not $java) {
    throw 'Could not find java.exe (JDK 17 preferred).'
}

$workspace = Join-Path ([IO.Path]::GetTempPath()) ('PaxclipInterop-' + [Guid]::NewGuid().ToString('N'))
$winExe = Join-Path $workspace 'WindowsInteropHarness.exe'
$ktClasses = Join-Path $workspace 'kt-classes'
New-Item -ItemType Directory -Force -Path $workspace | Out-Null
New-Item -ItemType Directory -Force -Path $ktClasses | Out-Null

function Encode-B64([string]$text) {
    return [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($text))
}

function Decode-B64([string]$b64) {
    if ([string]::IsNullOrEmpty($b64)) { return '' }
    return [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
}

function Parse-Response([string]$line) {
    if ([string]::IsNullOrWhiteSpace($line)) {
        throw 'Harness returned empty line (process may have exited).'
    }
    $parts = $line.Split(' ')
    $status = $parts[0]
    $map = @{ _status = $status; _raw = $line }
    for ($i = 1; $i -lt $parts.Length; $i++) {
        $idx = $parts[$i].IndexOf('=')
        if ($idx -gt 0) {
            $k = $parts[$i].Substring(0, $idx)
            $v = $parts[$i].Substring($idx + 1)
            $map[$k] = $v
        }
    }
    if ($status -eq 'ERR') {
        $msg = if ($map.ContainsKey('message')) { Decode-B64 $map['message'] } else { $line }
        throw "Harness error: $msg"
    }
    return $map
}

function Start-HarnessProcess([string]$fileName, [string]$arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $fileName
    $psi.Arguments = $arguments
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $false
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $proc = [System.Diagnostics.Process]::Start($psi)
    # Re-wrap StandardInput in UTF-8 without BOM so CJK/emoji arguments stay intact.
    $utf8Writer = New-Object System.IO.StreamWriter($proc.StandardInput.BaseStream, (New-Object System.Text.UTF8Encoding($false)))
    $utf8Writer.AutoFlush = $true
    return @{ Proc = $proc; In = $utf8Writer; Out = $proc.StandardOutput }
}

function Send-Command($h, [string]$cmd) {
    $h.In.WriteLine($cmd)
    $h.In.Flush()
    $line = $h.Out.ReadLine()
    return Parse-Response $line
}

function Assert-True([bool]$cond, [string]$msg) {
    if (-not $cond) { throw "ASSERTION FAILED: $msg" }
}

function Get-Sha256FileHex([string]$path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $fs = [System.IO.File]::OpenRead($path)
        try {
            $hash = $sha.ComputeHash($fs)
            return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
        } finally { $fs.Dispose() }
    } finally { $sha.Dispose() }
}

$processes = New-Object System.Collections.ArrayList

function Stop-Harness($h) {
    if ($null -eq $h) { return }
    try {
        if (-not $h.Proc.HasExited) {
            $h.In.WriteLine('QUIT')
            $h.In.Flush()
            $null = $h.Proc.WaitForExit(3000)
        }
    } catch {}
    try {
        if (-not $h.Proc.HasExited) { $h.Proc.Kill() }
    } catch {}
    try { $h.Proc.Dispose() } catch {}
}

$passed = 0

function Run-Step([string]$title, [scriptblock]$body) {
    Write-Host "RUN : $title"
    & $body
    $script:passed++
    Write-Host "PASS: $title"
}

try {
    Write-Host 'Compiling WindowsInteropHarness.exe ...'
    $winRefs = @(
        'System.dll', 'System.Core.dll', 'System.Drawing.dll', 'System.IO.Compression.dll',
        'System.IO.Compression.FileSystem.dll', 'System.Net.Http.dll', 'System.Security.dll',
        'System.Windows.Forms.dll', 'System.Web.dll', 'System.Web.Extensions.dll'
    ) -join ','
    $winSources = @(Get-ChildItem -LiteralPath (Join-Path $repositoryRoot 'src') -Filter '*.cs' | Sort-Object Name | ForEach-Object { $_.FullName })
    $winSources += Join-Path $PSScriptRoot 'cross-platform\WindowsInteropHarness.cs'
    $cscArgs = @('/nologo', '/target:exe', '/platform:x64', '/main:Clipman.Tests.WindowsInteropHarness', ('/out:' + $winExe), ('/reference:' + $winRefs)) + $winSources
    & $csc @cscArgs
    if ($LASTEXITCODE -ne 0) { throw "WindowsInteropHarness compilation failed (exit $LASTEXITCODE)" }

    Write-Host 'Compiling KotlinInteropHarness ...'
    $ktBase = Join-Path $repositoryRoot 'ClipmanAndroid\app\src\main\java\me\onj\clipman\filetransfer'
    $ktSources = @(
        (Join-Path $ktBase 'FileTransferJson.kt'),
        (Join-Path $ktBase 'FileTransferProtocol.kt'),
        (Join-Path $ktBase 'FileTransferFilter.kt'),
        (Join-Path $ktBase 'FileTransferMeta.kt'),
        (Join-Path $ktBase 'FileTransferLocalNetworkPolicy.kt'),
        (Join-Path $ktBase 'FileTransferCrypto.kt'),
        (Join-Path $ktBase 'FileTransferCache.kt'),
        (Join-Path $ktBase 'FileTransferTrustStore.kt'),
        (Join-Path $ktBase 'FileTransferInboxStore.kt'),
        (Join-Path $ktBase 'FileTransferFrames.kt'),
        (Join-Path $ktBase 'FileTransferManifest.kt'),
        (Join-Path $ktBase 'FileTransferDns.kt'),
        (Join-Path $ktBase 'FileTransferOutboxStore.kt'),
        (Join-Path $ktBase 'FileTransferClipAnnouncer.kt'),
        (Join-Path $ktBase 'FileTransferPullServer.kt'),
        (Join-Path $ktBase 'android\FileTransferPairingServer.kt'),
        (Join-Path $ktBase 'android\FileTransferPairingClient.kt'),
        (Join-Path $ktBase 'android\FileTransferPushReceiver.kt'),
        (Join-Path $ktBase 'android\FileTransferPushSender.kt'),
        (Join-Path $ktBase 'android\FileTransferPuller.kt'),
        (Join-Path $ktBase 'android\FileTransferListener.kt'),
        (Join-Path $ktBase '..\Localization.kt'),
        (Join-Path $ktBase '..\LocalizationCatalog.kt'),
        (Join-Path $PSScriptRoot 'cross-platform\KotlinInteropHarness.kt')
    )
    $kotlincArgs = @('-cp', (Join-Path $gradleLib '*'), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler') + $ktSources + @('-d', $ktClasses, '-no-stdlib', '-no-reflect', '-classpath', $kotlinStdlib)
    & $java @kotlincArgs
    if ($LASTEXITCODE -ne 0) { throw "KotlinInteropHarness compilation failed (exit $LASTEXITCODE)" }

    # Start Pair 1: WinA & KtA
    $winA = Start-HarnessProcess $winExe ''
    [void]$processes.Add($winA)
    $winAInfo = Send-Command $winA ("START " + (Encode-B64 (Join-Path $workspace 'winA')) + " " + (Encode-B64 'WIN-PC') + " allow")
    Assert-True ($winAInfo._status -eq 'READY' -and [int]$winAInfo.port -gt 0) 'WinA must start'

    $ktCp = "$ktClasses;$kotlinStdlib"
    $ktA = Start-HarnessProcess $java "-cp `"$ktCp`" me.onj.clipman.filetransfer.KotlinInteropHarness"
    [void]$processes.Add($ktA)
    $ktAInfo = Send-Command $ktA ("START " + (Encode-B64 (Join-Path $workspace 'ktA')) + " " + (Encode-B64 'ANDROID-PHONE') + " allow")
    Assert-True ($ktAInfo._status -eq 'READY' -and [int]$ktAInfo.port -gt 0) 'KtA must start'

    # 1. Discovery codec interop
    Run-Step 'UDP/mDNS announcement & query codec interop (Windows <-> Android)' {
        $winAnn = Send-Command $winA ("DNS_ANNOUNCE $($winAInfo.port) $($winAInfo.deviceId) " + (Encode-B64 'WIN-PC') + " $($winAInfo.pin)")
        $ktDec = Send-Command $ktA ("DNS_DECODE $($winAnn.packet) 192.168.8.103")
        Assert-True ($ktDec.found -eq 'True') 'Kotlin must decode Windows announcement'
        Assert-True ($ktDec.deviceId -eq $winAInfo.deviceId) 'Decoded Windows deviceId mismatch'
        Assert-True ([int]$ktDec.port -eq [int]$winAInfo.port) 'Decoded Windows port mismatch'
        Assert-True ($ktDec.pin -eq $winAInfo.pin) 'Decoded Windows pin mismatch'
        Assert-True ($ktDec.v3 -eq 'True') 'Decoded Windows v3 must be true'

        $ktAnn = Send-Command $ktA ("DNS_ANNOUNCE $($ktAInfo.port) $($ktAInfo.deviceId) " + (Encode-B64 'RMX3700') + " $($ktAInfo.pin) 192.168.8.102")
        $winObs = Send-Command $winA ("DNS_OBSERVE $($ktAnn.packet)")
        Assert-True ([int]$winObs.count -eq 1) 'Windows must observe Android announcement'
        Assert-True ($winObs.deviceId -eq $ktAInfo.deviceId) 'Windows observed deviceId mismatch'
        Assert-True ([int]$winObs.port -eq [int]$ktAInfo.port) 'Windows observed port mismatch'
        Assert-True ($winObs.address -eq '192.168.8.102') 'Windows observed IPv4 mismatch'
        Assert-True ($winObs.pin -eq $ktAInfo.pin) 'Windows observed pin mismatch'
        Assert-True ($winObs.v3 -eq 'True') 'Windows observed v3 must be true'

        $ktQ = Send-Command $ktA 'DNS_ENCODE_QUERY 77'
        $winQ = Send-Command $winA ("DNS_DECODE_QUERY $($ktQ.packet)")
        Assert-True ([int]$winQ.id -eq 77 -and $winQ.qname -eq '_clipman-file._tcp.local' -and $winQ.qu -eq 'True') 'Windows must decode Android PTR query with QU bit'

        # Windows QueryPacket equivalent via Kotlin isServiceQuery
        $ktIsQ = Send-Command $ktA ("DNS_IS_QUERY $($ktQ.packet)")
        Assert-True ([int]$ktIsQ.queryId -eq 77) 'Kotlin isServiceQuery must detect query id 77'
    }

    # 2. Untrusted security gate in both directions
    Run-Step 'Untrusted peer refused in both directions before pairing' {
        $probeFile = Join-Path $workspace 'untrusted-probe.txt'
        [System.IO.File]::WriteAllText($probeFile, 'untrusted bytes', (New-Object System.Text.UTF8Encoding($false)))

        $annRefused = Send-Command $winA ("ANNOUNCE_CLIP 127.0.0.1 $($ktAInfo.port) $($ktAInfo.pin) $($ktAInfo.deviceId) 65536 " + (Encode-B64 $probeFile))
        Assert-True ($annRefused.succeeded -eq 'False' -and $annRefused.reason -eq 'pair_required') "Expected pair_required for unpaired clip_meta, got $($annRefused.reason)"

        $pushRefused = Send-Command $winA ("SEND_TEXT 127.0.0.1 $($ktAInfo.port) $($ktAInfo.pin) $($ktAInfo.deviceId) " + (Encode-B64 'untrusted text'))
        Assert-True ($pushRefused.succeeded -eq 'False' -and $pushRefused.reason -eq 'pair_required') "Expected pair_required for unpaired transfer, got $($pushRefused.reason)"

        $ktInbox = Send-Command $ktA 'INBOX_INFO'
        Assert-True ([int]$ktInbox.count -eq 0 -and [int64]$ktInbox.cacheBytes -eq 0) 'Unpaired attempts must leave Android inbox & cache empty'

        $ktSendRefused = Send-Command $ktA ("SEND_TEXT 127.0.0.1 $($winAInfo.port) $($winAInfo.pin) $($winAInfo.deviceId) " + (Encode-B64 'untrusted from android'))
        Assert-True ($ktSendRefused.succeeded -eq 'False' -and $ktSendRefused.reason -eq 'pair_required') "Expected pair_required from Windows endpoint, got $($ktSendRefused.reason)"
    }

    # 3. PC -> Phone pairing (Schannel client -> JCA server)
    Run-Step 'PC -> Phone pair_request: decline, cooldown, approve, and already_paired' {
        $ktDecline = Start-HarnessProcess $java "-cp `"$ktCp`" me.onj.clipman.filetransfer.KotlinInteropHarness"
        [void]$processes.Add($ktDecline)
        $ktDeclineInfo = Send-Command $ktDecline ("START " + (Encode-B64 (Join-Path $workspace 'ktDecline')) + " " + (Encode-B64 'ANDROID-DECLINE') + " deny")
        $declined = Send-Command $winA ("PAIR_REQUEST 127.0.0.1 $($ktDeclineInfo.port) $($ktDeclineInfo.deviceId) -")
        Assert-True ($declined.succeeded -eq 'False' -and $declined.reason -eq 'pairing_declined') "Expected pairing_declined, got $($declined.reason)"
        $ktTrustAfterDecline = Send-Command $ktDecline 'TRUST_INFO'
        Assert-True ([int]$ktTrustAfterDecline.count -eq 0) 'Declined pairing must not persist trust on Android'

        # Immediate retry after decline must be throttled by the cooldown (F-02).
        $null = Send-Command $ktDecline 'SET_APPROVE allow'
        $cooldown = Send-Command $winA ("PAIR_REQUEST 127.0.0.1 $($ktDeclineInfo.port) $($ktDeclineInfo.deviceId) -")
        Assert-True ($cooldown.succeeded -eq 'False' -and $cooldown.reason -eq 'pairing_rate_limited') "Expected pairing_rate_limited during decline cooldown, got $($cooldown.reason)"

        $null = Send-Command $ktA 'SET_APPROVE allow'
        $approved = Send-Command $winA ("PAIR_REQUEST 127.0.0.1 $($ktAInfo.port) $($ktAInfo.deviceId) -")
        Assert-True ($approved.succeeded -eq 'True' -and $approved.alreadyPaired -eq 'False') ("PC->Phone pairing failed: " + (Decode-B64 $approved.message))

        $winTrust = Send-Command $winA 'TRUST_INFO'
        $ktTrust = Send-Command $ktA 'TRUST_INFO'
        Assert-True ([int]$winTrust.count -eq 1 -and $winTrust.pin -eq $ktAInfo.pin) 'Windows trust store must save Android pin'
        Assert-True ([int]$ktTrust.count -eq 1 -and $ktTrust.pin -eq $winAInfo.pin) 'Android trust store must save Windows pin'
        Assert-True ([int]$ktTrust.port -eq [int]$winAInfo.port) "Android must save Windows listen_port ($($winAInfo.port)), got $($ktTrust.port)"

        $again = Send-Command $winA ("PAIR_REQUEST 127.0.0.1 $($ktAInfo.port) $($ktAInfo.deviceId) $($ktAInfo.pin)")
        Assert-True ($again.succeeded -eq 'True' -and $again.alreadyPaired -eq 'True') 'Repeat PC->Phone pair_request must return alreadyPaired=True'
    }

    # 4. Phone -> PC pairing (JCA client -> Schannel server) on fresh pair WinB & KtB
    $winB = Start-HarnessProcess $winExe ''
    [void]$processes.Add($winB)
    $winBInfo = Send-Command $winB ("START " + (Encode-B64 (Join-Path $workspace 'winB')) + " " + (Encode-B64 'WIN-PC-B') + " allow")
    $winBDecline = Start-HarnessProcess $winExe ''
    [void]$processes.Add($winBDecline)
    $winBDeclineInfo = Send-Command $winBDecline ("START " + (Encode-B64 (Join-Path $workspace 'winBDecline')) + " " + (Encode-B64 'WIN-PC-DECLINE') + " deny")
    $ktB = Start-HarnessProcess $java "-cp `"$ktCp`" me.onj.clipman.filetransfer.KotlinInteropHarness"
    [void]$processes.Add($ktB)
    $ktBInfo = Send-Command $ktB ("START " + (Encode-B64 (Join-Path $workspace 'ktB')) + " " + (Encode-B64 'ANDROID-B') + " allow")

    Run-Step 'Phone -> PC pair_request: decline, cooldown, approve, already_paired & listen_port preservation' {
        $declined = Send-Command $ktB ("PAIR_REQUEST 127.0.0.1 $($winBDeclineInfo.port) $($winBDeclineInfo.deviceId) $($winBDeclineInfo.pin)")
        Assert-True ($declined.succeeded -eq 'False' -and $declined.reason -eq 'pairing_declined') "Expected pairing_declined, got $($declined.reason)"
        $winBTrust0 = Send-Command $winBDecline 'TRUST_INFO'
        Assert-True ([int]$winBTrust0.count -eq 0) 'Declined pairing must not persist trust on Windows'

        # Immediate retry after decline must be throttled by the cooldown (F-02).
        $null = Send-Command $winBDecline 'SET_APPROVE allow'
        $cooldown = Send-Command $ktB ("PAIR_REQUEST 127.0.0.1 $($winBDeclineInfo.port) $($winBDeclineInfo.deviceId) $($winBDeclineInfo.pin)")
        Assert-True ($cooldown.succeeded -eq 'False' -and $cooldown.reason -eq 'pairing_rate_limited') "Expected pairing_rate_limited during decline cooldown, got $($cooldown.reason)"

        $approved = Send-Command $ktB ("PAIR_REQUEST 127.0.0.1 $($winBInfo.port) $($winBInfo.deviceId) $($winBInfo.pin)")
        Assert-True ($approved.succeeded -eq 'True' -and $approved.alreadyPaired -eq 'False') ("Phone->PC pairing failed: " + (Decode-B64 $approved.message))

        $winBTrust = Send-Command $winB 'TRUST_INFO'
        $ktBTrust = Send-Command $ktB 'TRUST_INFO'
        Assert-True ([int]$winBTrust.count -eq 1 -and $winBTrust.pin -eq $ktBInfo.pin) 'Windows must save Android B pin'
        Assert-True ([int]$winBTrust.port -eq [int]$ktBInfo.port) "Windows must store Android listen_port=$($ktBInfo.port), got $($winBTrust.port)"
        Assert-True ([int]$ktBTrust.count -eq 1 -and $ktBTrust.pin -eq $winBInfo.pin) 'Android B must save Windows B pin'

        # Verify already_paired does NOT overwrite peer listen_port with Windows's own port (FileTransferEndpoint.cs fix)
        $again = Send-Command $ktB ("PAIR_REQUEST 127.0.0.1 $($winBInfo.port) $($winBInfo.deviceId) $($winBInfo.pin)")
        Assert-True ($again.succeeded -eq 'True' -and $again.alreadyPaired -eq 'True') 'Repeat Phone->PC pair_request must return alreadyPaired=True'
        $winBTrustAfter = Send-Command $winB 'TRUST_INFO'
        Assert-True ([int]$winBTrustAfter.port -eq [int]$ktBInfo.port) "already_paired must preserve Android listen_port=$($ktBInfo.port), got $($winBTrustAfter.port)"
    }

    # 5. PC -> Phone Clipboard Text (payload="text")
    Run-Step 'PC -> Phone clipboard text delivers as native text (zero cached files)' {
        $sampleText = "Hello 跨设备剪贴板 🚀 line1`nline2!"
        $res = Send-Command $winA ("SEND_TEXT 127.0.0.1 $($ktAInfo.port) $($ktAInfo.pin) $($ktAInfo.deviceId) " + (Encode-B64 $sampleText))
        Assert-True ($res.succeeded -eq 'True' -and $res.state -eq 'Completed') ("PC->Phone SEND_TEXT failed: $($res.reason) " + (Decode-B64 $res.message))

        $ib = Send-Command $ktA 'INBOX_INFO'
        Assert-True ([int]$ib.count -eq 1 -and $ib.state -eq 'CACHED') 'Text clip must be in CACHED state'
        Assert-True ($ib.isText -eq 'True') 'Text clip must have isText=true'
        Assert-True ((Decode-B64 $ib.text) -eq $sampleText) 'Inbox textContent mismatch'
        Assert-True ((Decode-B64 $ib.lastText) -eq $sampleText) 'onTextReceived callback text mismatch'
        Assert-True ([int]$ib.textEvents -eq 1) 'onTextReceived callback count must be 1'
        Assert-True ([string]::IsNullOrEmpty((Decode-B64 $ib.paths))) 'Text clip must have empty cachedPaths'
        Assert-True ([int64]$ib.cacheBytes -eq 0) "Text clip must not write files to cache, cacheBytes=$($ib.cacheBytes)"
    }

    # 6. PC -> Phone small multi-file v1 push (150 KiB binary + 0-byte + CJK filename)
    Run-Step 'PC -> Phone multi-file + 0-byte + CJK v1 push commits exact SHA-256 bytes' {
        $srcDir = Join-Path $workspace 'src-push'
        New-Item -ItemType Directory -Force -Path $srcDir | Out-Null
        $f1 = Join-Path $srcDir 'binary-150k.bin'
        $f2 = Join-Path $srcDir 'empty-zero.txt'
        $f3 = Join-Path $srcDir '测试报告.pdf'
        $bytes1 = New-Object byte[] (150 * 1024 + 37)
        for ($i = 0; $i -lt $bytes1.Length; $i++) { $bytes1[$i] = [byte](($i * 13 + 7) % 251) }
        [System.IO.File]::WriteAllBytes($f1, $bytes1)
        [System.IO.File]::WriteAllBytes($f2, (New-Object byte[] 0))
        [System.IO.File]::WriteAllText($f3, '%PDF-1.4 中文内容校验', (New-Object System.Text.UTF8Encoding($false)))

        $h1 = Get-Sha256FileHex $f1
        $h2 = Get-Sha256FileHex $f2
        $h3 = Get-Sha256FileHex $f3

        $res = Send-Command $winA ("SEND_FILES 127.0.0.1 $($ktAInfo.port) $($ktAInfo.pin) $($ktAInfo.deviceId) 65536 " + (Encode-B64 "$f1|$f2|$f3"))
        Assert-True ($res.succeeded -eq 'True' -and $res.state -eq 'Completed') ("PC->Phone SEND_FILES failed: $($res.reason) " + (Decode-B64 $res.message))

        $ib = Send-Command $ktA 'INBOX_INFO'
        Assert-True ($ib.state -eq 'CACHED' -and $ib.isText -eq 'False') 'File push must arrive as CACHED file record'
        $landed = (Decode-B64 $ib.paths).Split('|')
        Assert-True ($landed.Count -eq 3) "Expected 3 cached files, got $($landed.Count)"
        $byName = @{}
        foreach ($lp in $landed) {
            $leaf = [System.IO.Path]::GetFileName($lp)
            $byName[$leaf] = $lp
        }
        $pBin = ($landed | Where-Object { $_ -like '*binary-150k.bin' } | Select-Object -First 1)
        $pEmpty = ($landed | Where-Object { $_ -like '*empty-zero.txt' } | Select-Object -First 1)
        $pPdf = ($landed | Where-Object { $_ -like '*测试报告.pdf' } | Select-Object -First 1)
        Assert-True (-not [string]::IsNullOrEmpty($pBin) -and (Get-Sha256FileHex $pBin) -eq $h1) 'File 1 SHA-256 mismatch'
        Assert-True (-not [string]::IsNullOrEmpty($pEmpty) -and (Get-Sha256FileHex $pEmpty) -eq $h2) '0-byte file SHA-256 mismatch'
        Assert-True (-not [string]::IsNullOrEmpty($pPdf) -and (Get-Sha256FileHex $pPdf) -eq $h3) 'CJK PDF file SHA-256 mismatch'
    }

    # 7. PC -> Phone v3 clip_meta announcement + on-demand pull + source_changed check
    Run-Step 'PC -> Phone v3 clip_meta announcement + on-demand pull + source_changed guard' {
        $srcDir = Join-Path $workspace 'src-pull'
        New-Item -ItemType Directory -Force -Path $srcDir | Out-Null
        $big = Join-Path $srcDir 'video-200k.mp4'
        $empty = Join-Path $srcDir 'marker.empty'
        $bigBytes = New-Object byte[] (200 * 1024 + 91)
        for ($i = 0; $i -lt $bigBytes.Length; $i++) { $bigBytes[$i] = [byte](($i * 29 + 3) % 253) }
        [System.IO.File]::WriteAllBytes($big, $bigBytes)
        [System.IO.File]::WriteAllBytes($empty, (New-Object byte[] 0))
        $bigSha = Get-Sha256FileHex $big
        $emptySha = Get-Sha256FileHex $empty

        $ann = Send-Command $winA ("ANNOUNCE_CLIP 127.0.0.1 $($ktAInfo.port) $($ktAInfo.pin) $($ktAInfo.deviceId) 65536 " + (Encode-B64 "$big|$empty"))
        Assert-True ($ann.succeeded -eq 'True' -and $ann.alreadyCached -eq 'False') ("Announcement failed: $($ann.reason) " + (Decode-B64 $ann.message))

        $ibBefore = Send-Command $ktA 'INBOX_INFO'
        Assert-True ($ibBefore.state -eq 'WAITING_DOWNLOAD') "Announced clip must be WAITING_DOWNLOAD, got $($ibBefore.state)"

        $pulled = Send-Command $ktA ("PULL_CLIP 127.0.0.1 $($winAInfo.port) $($winAInfo.pin) $($ann.clipId)")
        Assert-True ($pulled.succeeded -eq 'True') ("v3 pull failed: $($pulled.reason) " + (Decode-B64 $pulled.message))
        $landed = (Decode-B64 $pulled.paths).Split('|')
        Assert-True ($landed.Count -eq 2) "Expected 2 pulled files, got $($landed.Count)"
        Assert-True ((Get-Sha256FileHex $landed[0]) -eq $bigSha) 'Pulled 200K file SHA-256 mismatch'
        Assert-True ((Get-Sha256FileHex $landed[1]) -eq $emptySha) 'Pulled 0-byte file SHA-256 mismatch'

        # Now mutate source after announcement -> pull must refuse with source_changed
        $mut = Join-Path $srcDir 'mutated.bin'
        [System.IO.File]::WriteAllBytes($mut, ([byte[]](1..128)))
        $ann2 = Send-Command $winA ("ANNOUNCE_CLIP 127.0.0.1 $($ktAInfo.port) $($ktAInfo.pin) $($ktAInfo.deviceId) 65536 " + (Encode-B64 $mut))
        Assert-True ($ann2.succeeded -eq 'True') 'Second announcement must succeed'
        [System.IO.File]::WriteAllBytes($mut, ([byte[]](1..200)))
        $pullMut = Send-Command $ktA ("PULL_CLIP 127.0.0.1 $($winAInfo.port) $($winAInfo.pin) $($ann2.clipId)")
        Assert-True ($pullMut.succeeded -eq 'False' -and $pullMut.reason -eq 'source_changed') "Expected source_changed refusal, got $($pullMut.reason)"
    }

    # 8. Phone -> PC clipboard text & file push (using paired WinB <-> KtB)
    Run-Step 'Phone -> PC clipboard text and file push delivered to Windows Endpoint' {
        $phoneText = "手机发给电脑的文本 ✅ 456"
        $resText = Send-Command $ktB ("SEND_TEXT 127.0.0.1 $($winBInfo.port) $($winBInfo.pin) $($winBInfo.deviceId) " + (Encode-B64 $phoneText))
        Assert-True ($resText.succeeded -eq 'True') ("Phone->PC SEND_TEXT failed: $($resText.reason) " + (Decode-B64 $resText.message))

        $winGotText = Send-Command $winB 'WAIT_RECEIVED 5000'
        Assert-True ($winGotText.found -eq 'True' -and $winGotText.payload -eq 'text') 'Windows must receive payload=text'
        Assert-True ((Decode-B64 $winGotText.text) -eq $phoneText) 'Windows received text mismatch'

        $phoneFile = Join-Path $workspace 'phone-doc.pdf'
        $pBytes = New-Object byte[] (140 * 1024 + 55)
        for ($i = 0; $i -lt $pBytes.Length; $i++) { $pBytes[$i] = [byte](($i * 17 + 5) % 249) }
        [System.IO.File]::WriteAllBytes($phoneFile, $pBytes)
        $pSha = Get-Sha256FileHex $phoneFile

        $resFile = Send-Command $ktB ("SEND_FILE 127.0.0.1 $($winBInfo.port) $($winBInfo.pin) $($winBInfo.deviceId) " + (Encode-B64 $phoneFile))
        Assert-True ($resFile.succeeded -eq 'True') ("Phone->PC SEND_FILE failed: $($resFile.reason) " + (Decode-B64 $resFile.message))

        $winGotFile = Send-Command $winB 'WAIT_RECEIVED 5000'
        Assert-True ($winGotFile.found -eq 'True' -and $winGotFile.payload -eq 'files') 'Windows must receive payload=files'
        $winLanded = (Decode-B64 $winGotFile.paths).Split('|')
        Assert-True ($winLanded.Count -eq 1 -and (Get-Sha256FileHex $winLanded[0]) -eq $pSha) 'Windows received file SHA-256 mismatch'
    }

    # 9. Phone -> PC v3 announcement, and Windows downloads it from the Android pull server
    Run-Step 'Phone -> PC v3 clip_meta announcement + Windows pull from Android pull server' {
        $srcDir = Join-Path $workspace 'src-phone-offer'
        New-Item -ItemType Directory -Force -Path $srcDir | Out-Null
        $big = Join-Path $srcDir 'phone-video-260k.mp4'
        $note = Join-Path $srcDir 'phone-note.txt'
        $bigBytes = New-Object byte[] (260 * 1024 + 59)
        for ($i = 0; $i -lt $bigBytes.Length; $i++) { $bigBytes[$i] = [byte](($i * 37 + 11) % 251) }
        [System.IO.File]::WriteAllBytes($big, $bigBytes)
        [System.IO.File]::WriteAllText($note, '手机公告给电脑的文本文件 ✅', (New-Object System.Text.UTF8Encoding($false)))
        $bigSha = Get-Sha256FileHex $big
        $noteSha = Get-Sha256FileHex $note

        $ann = Send-Command $ktB ("ANNOUNCE_CLIP 127.0.0.1 $($winBInfo.port) $($winBInfo.pin) $($winBInfo.deviceId) " + (Encode-B64 "$big|$note"))
        Assert-True ($ann.succeeded -eq 'True') ("Phone announcement failed: $($ann.reason) " + (Decode-B64 $ann.message))
        Assert-True ($ann.alreadyCached -eq 'False') 'First phone announcement must not be alreadyCached'
        Assert-True (-not [string]::IsNullOrEmpty($ann.clipId)) 'Phone announcement must return a clipId'

        $pulled = Send-Command $winB ("PULL_CLIP 127.0.0.1 $($ktBInfo.port) $($ktBInfo.pin) $($ktBInfo.deviceId) $($ann.clipId)")
        Assert-True ($pulled.succeeded -eq 'True') ("Windows pull from Android failed: $($pulled.reason) " + (Decode-B64 $pulled.message))
        $landed = (Decode-B64 $pulled.paths).Split('|')
        Assert-True ($landed.Count -eq 2) "Expected 2 files pulled from the phone, got $($landed.Count)"
        $byName = @{}
        foreach ($path in $landed) { $byName[[System.IO.Path]::GetFileName($path)] = $path }
        Assert-True ($byName.ContainsKey('phone-video-260k.mp4') -and (Get-Sha256FileHex $byName['phone-video-260k.mp4']) -eq $bigSha) 'Pulled video SHA-256 mismatch'
        Assert-True ($byName.ContainsKey('phone-note.txt') -and (Get-Sha256FileHex $byName['phone-note.txt']) -eq $noteSha) 'Pulled note SHA-256 mismatch'
        Assert-True ($pulled.state -eq 'CACHED') "Windows clip record must end CACHED, got $($pulled.state)"

        $outbox = Send-Command $ktB "OUTBOX_INFO $($ann.clipId)"
        Assert-True ($outbox.state -eq 'SERVED') "Phone outbox must record the download, got $($outbox.state)"
        Assert-True ((Decode-B64 $outbox.servedName) -eq 'WIN-PC-B') "Phone outbox must name the downloading device, got $(Decode-B64 $outbox.servedName)"
        Assert-True ($outbox.names -eq (Encode-B64 'phone-video-260k.mp4|phone-note.txt')) 'Phone outbox must keep the announced names'
    }

    # 10. Phone -> PC multi-file v1 push (two small files incl. a 0-byte one) as a single clip
    Run-Step 'Phone -> PC multi-file push arrives as one clipboard entry with exact bytes' {
        $srcDir = Join-Path $workspace 'src-phone-push'
        New-Item -ItemType Directory -Force -Path $srcDir | Out-Null
        $one = Join-Path $srcDir 'phone-a.bin'
        $two = Join-Path $srcDir 'phone-empty.txt'
        $bytes = New-Object byte[] (70 * 1024 + 13)
        for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [byte](($i * 41 + 2) % 247) }
        [System.IO.File]::WriteAllBytes($one, $bytes)
        [System.IO.File]::WriteAllBytes($two, (New-Object byte[] 0))
        $oneSha = Get-Sha256FileHex $one
        $twoSha = Get-Sha256FileHex $two

        $push = Send-Command $ktB ("SEND_FILES 127.0.0.1 $($winBInfo.port) $($winBInfo.pin) $($winBInfo.deviceId) " + (Encode-B64 "$one|$two"))
        Assert-True ($push.succeeded -eq 'True') ("Phone multi-file push failed: $($push.reason) " + (Decode-B64 $push.message))

        $got = Send-Command $winB 'WAIT_RECEIVED 5000'
        Assert-True ($got.found -eq 'True' -and $got.payload -eq 'files') 'Windows must receive the phone multi-file push as payload=files'
        $paths = (Decode-B64 $got.paths).Split('|')
        Assert-True ($paths.Count -eq 2) "Expected 2 pushed files, got $($paths.Count)"
        $byName = @{}
        foreach ($path in $paths) { $byName[[System.IO.Path]::GetFileName($path)] = $path }
        Assert-True ($byName.ContainsKey('phone-a.bin') -and (Get-Sha256FileHex $byName['phone-a.bin']) -eq $oneSha) 'Pushed phone-a.bin SHA-256 mismatch'
        Assert-True ($byName.ContainsKey('phone-empty.txt') -and (Get-Sha256FileHex $byName['phone-empty.txt']) -eq $twoSha) 'Pushed 0-byte file SHA-256 mismatch'
    }

    Write-Host "All $passed cross-platform Windows C# (Schannel) <-> Android Kotlin (JCA) interop scenarios PASSED."
}
finally {
    foreach ($p in $processes) { Stop-Harness $p }
    if (Test-Path -LiteralPath $workspace) {
        Remove-Item -LiteralPath $workspace -Recurse -Force -ErrorAction SilentlyContinue
    }
}
