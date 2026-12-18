<#
生成 file-transfer/3 的共享测试向量（M1.0 契约冻结）。任何一端（C# / Swift / Kotlin / Go）都必须对同一份
输出得到相同结论；本脚本是这些数字的唯一来源，向量文件不允许手改。

用法：powershell -File gen-v3-vectors.ps1
输出：v3-meta-cases.json、filter-cases.json、pair-proof-cases.json、cut-confirm-cases.json（与本脚本同目录）

冻结内容见 docs/file-transfer/12-file-transfer-3-contract-freeze.md：
* FILE_CLIP_META（帧 26）字段、meta-digest 行格式与拒绝原因；
* 传输前敏感过滤的判定顺序与原因码；
* 配对证明（pair-proof-cases.json）：ECDH P-256 + HKDF/SHA-256 配对密钥。
#>

$ErrorActionPreference = 'Stop'
$US = [char]0x1F
$LF = [char]0x0A

function Write-TextFile([string]$path, [string]$text) {
    # 显式 LF + 无 BOM：重新生成必须得到逐字节相同的文件。
    $text = ($text -replace "`r`n", "`n")
    if (-not $text.EndsWith("`n")) { $text += "`n" }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($path, $text, $utf8)
}

function Get-Sha256Hex([byte[]]$data) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($data)
        return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
    } finally {
        $sha.Dispose()
    }
}

function Get-HexBytes([string]$hex) {
    $bytes = New-Object byte[] ($hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        $bytes[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16)
    }
    return $bytes
}

function New-PrivateParams([string]$x, [string]$y, [string]$d) {
    $point = New-Object System.Security.Cryptography.ECPoint
    $point.X = Get-HexBytes $x
    $point.Y = Get-HexBytes $y
    $parameters = New-Object System.Security.Cryptography.ECParameters
    $parameters.Curve = [System.Security.Cryptography.ECCurve+NamedCurves]::nistP256
    $parameters.Q = $point
    $parameters.D = Get-HexBytes $d
    return $parameters
}

function New-PublicParams([string]$x, [string]$y) {
    $point = New-Object System.Security.Cryptography.ECPoint
    $point.X = Get-HexBytes $x
    $point.Y = Get-HexBytes $y
    $parameters = New-Object System.Security.Cryptography.ECParameters
    $parameters.Curve = [System.Security.Cryptography.ECCurve+NamedCurves]::nistP256
    $parameters.Q = $point
    return $parameters
}

# 固定的 P-256 密钥对。d 是私钥标量，x/y 是对应的公钥坐标（可由 d 独立验算）。
$keys = [ordered]@{
    recipient = [ordered]@{
        x = '0217e617f0b6443928278f96999e69a23a4f2c152bdf6d6cdf66e5b80282d4ed'
        y = '194a7debcb97712d2dda3ca85aa8765a56f45fc758599652f2897c65306e5794'
        d = '1111111111111111111111111111111111111111111111111111111111111111'
    }
    ephemeral = [ordered]@{
        x = 'd65a93977caa3d1b081852ff57a79e465f1660577304baead505dd3a48589cf3'
        y = '50185e895372df6221ea3a137557e473fddb6755f05bd507c3c533fce9c91285'
        d = '2222222222222222222222222222222222222222222222222222222222222222'
    }
}

$recipientKey = $keys.recipient
$ephemeralKey = $keys.ephemeral

$recipientPrivate = New-PrivateParams $recipientKey.x $recipientKey.y $recipientKey.d
$ephemeralPrivate = New-PrivateParams $ephemeralKey.x $ephemeralKey.y $ephemeralKey.d
$recipientPublic = New-PublicParams $recipientKey.x $recipientKey.y
$ephemeralPublic = New-PublicParams $ephemeralKey.x $ephemeralKey.y
$hashAlgorithm = [System.Security.Cryptography.HashAlgorithmName]::SHA256

# ---- 过滤规则向量 -------------------------------------------------------------

$defaults = [ordered]@{
    auto_cache_mode      = 'small'
    auto_cache_max_bytes = 20971520
    skip_hidden          = $true
    skip_system          = $true
    blocked_extensions   = @('.key', '.pem', '.p12', '.pfx', '.kdbx', '.env', '.ppk', '.ovpn', '.tmp')
    auto_cache_kinds     = @('document', 'image', 'audio')
    excluded_directories = @('C:\Users\test\.ssh')
    excluded_applications = @('KeePassXC')
}

function New-FilterCase([string]$name, [hashtable]$probe, [string]$mode, [bool]$skipped, [string]$reason) {
    $normalized = [ordered]@{
        name            = $probe.name
        is_directory    = [bool]$probe.is_directory
        reparse_point   = [bool]$probe.reparse_point
        device_file     = [bool]$probe.device_file
        hidden          = [bool]$probe.hidden
        system          = [bool]$probe.system
        size            = [long]$probe.size
        application     = $probe.application
        full_path       = $probe.full_path
    }
    return [ordered]@{
        name   = $name
        input  = $normalized
        expect = [ordered]@{
            skipped = $skipped
            mode    = $mode
            reason  = $reason
        }
    }
}

$filterCases = @(
    New-FilterCase -name 'folder-is-never-automatic' -probe @{ name = 'Photos'; is_directory = $true; size = 0; application = 'explorer.exe'; full_path = 'C:\Work\Photos' } -mode '' -skipped $true -reason 'skip_folder'
    New-FilterCase -name 'junction-is-never-followed' -probe @{ name = 'link'; reparse_point = $true; size = 1024; application = 'explorer.exe'; full_path = 'C:\Work\link' } -mode '' -skipped $true -reason 'skip_reparse'
    New-FilterCase -name 'device-file-is-refused' -probe @{ name = 'nul'; device_file = $true; size = 0; application = 'explorer.exe'; full_path = 'C:\Work\nul' } -mode '' -skipped $true -reason 'skip_special'
    New-FilterCase -name 'hidden-file-is-skipped-first' -probe @{ name = 'private.pem'; hidden = $true; size = 209715200; application = 'explorer.exe'; full_path = 'C:\Work\private.pem' } -mode '' -skipped $true -reason 'skip_hidden'
    New-FilterCase -name 'system-file-is-skipped' -probe @{ name = 'boot.ini'; system = $true; size = 512; application = 'explorer.exe'; full_path = 'C:\boot.ini' } -mode '' -skipped $true -reason 'skip_system'
    New-FilterCase -name 'excluded-folder-wins-over-size' -probe @{ name = 'id_rsa'; size = 1024; application = 'explorer.exe'; full_path = 'C:\Users\test\.ssh\id_rsa' } -mode '' -skipped $true -reason 'skip_excluded_directory'
    New-FilterCase -name 'ignored-app-keeps-the-copy-local' -probe @{ name = 'vault.kdbx'; size = 8192; application = 'KeePassXC.exe'; full_path = 'C:\Work\vault.kdbx' } -mode '' -skipped $true -reason 'skip_source_app'
    New-FilterCase -name 'blocked-extension-is-refused' -probe @{ name = 'server.pem'; size = 4096; application = 'explorer.exe'; full_path = 'C:\Work\server.pem' } -mode '' -skipped $true -reason 'skip_extension'
    New-FilterCase -name 'blocked-extension-is-case-insensitive' -probe @{ name = 'Server.PEM'; size = 4096; application = 'explorer.exe'; full_path = 'C:\Work\Server.PEM' } -mode '' -skipped $true -reason 'skip_extension'
    New-FilterCase -name 'small-file-is-cached' -probe @{ name = 'report.pdf'; size = 5242880; application = 'explorer.exe'; full_path = 'C:\Work\report.pdf' } -mode 'auto_cache' -skipped $false -reason 'auto_cache_small'
    New-FilterCase -name 'threshold-is-inclusive' -probe @{ name = 'clip.mp4'; size = 20971520; application = 'explorer.exe'; full_path = 'C:\Work\clip.mp4' } -mode 'auto_cache' -skipped $false -reason 'auto_cache_small'
    New-FilterCase -name 'one-byte-over-the-threshold-waits' -probe @{ name = 'clip.mp4'; size = 20971521; application = 'explorer.exe'; full_path = 'C:\Work\clip.mp4' } -mode 'on_demand' -skipped $false -reason 'on_demand_large'
    New-FilterCase 'empty-file-is-cached' @{ name = 'notes.txt'; size = 0; application = 'explorer.exe'; full_path = 'C:\Work\notes.txt' } 'auto_cache' $false 'auto_cache_small'
)

$typesCases = @(
    New-FilterCase -name 'types-mode-caches-a-document' -probe @{ name = 'contract.pdf'; size = 1024; application = 'explorer.exe'; full_path = 'C:\Work\contract.pdf' } -mode 'auto_cache' -skipped $false -reason 'auto_cache_type'
    New-FilterCase -name 'types-mode-waits-for-an-archive' -probe @{ name = 'backup.zip'; size = 1024; application = 'explorer.exe'; full_path = 'C:\Work\backup.zip' } -mode 'on_demand' -skipped $false -reason 'on_demand_type'
    New-FilterCase 'types-mode-waits-for-a-video' @{ name = 'movie.mkv'; size = 1024; application = 'explorer.exe'; full_path = 'C:\Work\movie.mkv' } 'on_demand' $false 'on_demand_type'
)

$offCases = @(
    New-FilterCase 'off-mode-waits-for-every-file' @{ name = 'notes.txt'; size = 16; application = 'explorer.exe'; full_path = 'C:\Work\notes.txt' } 'on_demand' $false 'on_demand_policy_off'
)

$filterDoc = [ordered]@{
    protocol   = 'file-transfer/3'
    scope      = 'Pre-transfer filter and size policy (ADR section 3.6)'
    rule_order = @('folder', 'reparse_point', 'device_file', 'hidden', 'system', 'excluded_directory', 'source_app', 'blocked_extension', 'size_or_type')
    reason_source = 'These reason codes are the only spellings; clients must not invent synonyms.'
    defaults   = $defaults
    batch_rule = 'One file over the threshold, or a whole selection over it, moves every file of the batch to on_demand.'
    batches    = @(
        [ordered]@{
            name  = 'two-small-files-stay-auto'
            files = @(2097152, 4194304)
            expect_mode = 'auto_cache'
        },
        [ordered]@{
            name  = 'batch-total-over-threshold-waits'
            files = @(20971520, 20971520)
            expect_mode = 'on_demand'
        },
        [ordered]@{
            name  = 'one-large-file-moves-the-batch'
            files = @(1024, 20971521)
            expect_mode = 'on_demand'
        }
    )
    cases      = @(
        [ordered]@{ rules = 'defaults'; cases = $filterCases },
        [ordered]@{ rules = 'types'; cases = $typesCases },
        [ordered]@{ rules = 'off'; cases = $offCases }
    )
}

# ---- FILE_CLIP_META 向量 -----------------------------------------------------

function Get-MetaLine([object]$file, [int]$index) {
    return (@(
        $index.ToString([System.Globalization.CultureInfo]::InvariantCulture),
        $file.relative_name,
        $file.extension,
        $file.mime_type,
        ([long]$file.size).ToString([System.Globalization.CultureInfo]::InvariantCulture),
        ([long]$file.modified_unix_ms).ToString([System.Globalization.CultureInfo]::InvariantCulture),
        $(if ($null -eq $file.sha256) { '' } else { $file.sha256 })
    ) -join $US)
}

function Get-CompleteMeta([System.Collections.Specialized.OrderedDictionary]$meta, [string[]]$names, [long[]]$sizes, [long[]]$modified, [string[]]$sha, [string]$extension, [string]$mime) {
    $files = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $names.Count; $i++) {
        $files.Add([ordered]@{
            entry_index     = $i
            relative_name   = $names[$i]
            extension       = $(if ($extension -and $i -eq 0) { $extension } else { [System.IO.Path]::GetExtension($names[$i]).ToLowerInvariant() })
            mime_type       = $(if ($mime) { $mime } else { 'application/octet-stream' })
            size            = $sizes[$i]
            modified_unix_ms = $modified[$i]
            sha256          = $(if ($null -eq $sha -or $null -eq $sha[$i]) { '' } else { $sha[$i] })
        })
    }
    $lines = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $files.Count; $i++) { $lines.Add((Get-MetaLine $files[$i] $i)) }
    $digest = Get-Sha256Hex ([System.Text.Encoding]::UTF8.GetBytes(($lines -join $LF)))
    $meta['files'] = $files
    $meta['meta_digest'] = $digest
    return $meta
}

function New-BaseMeta([string]$mode, [long]$totalBytes, [int]$totalFiles) {
    return [ordered]@{
        protocol          = 'file-transfer/3'
        clip_id           = '0123456789abcdef0123456789abcdef'
        source_device_id  = 'did:clipman:cert:0123456789abcdef0123456789abcdef'
        created_unix_ms   = 1790000000000
        expires_unix_ms   = 179000864000000
        transfer_mode     = $mode
        total_files       = $totalFiles
        total_bytes       = $totalBytes
        chunk_size        = 4194304
    }
}

$smallSha = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'

$metaValid1 = Get-CompleteMeta (New-BaseMeta 'on_demand' 314572812 2) @('demo.mp4', 'notes.txt') @(314572800, 12) @(1765000000000, 1765000100000) @($null, $smallSha) '' ''
$metaValid2 = Get-CompleteMeta (New-BaseMeta 'auto_cache' 3 2) @('alpha.txt', 'beta.txt') @(3, 0) @(1765000000000, 1765000000000) @($smallSha, $smallSha) '' ''
$metaValid3 = Get-CompleteMeta (New-BaseMeta 'manual' 1024 1) @('资料 名称.pdf') @(1024) @(1765000000000) @($smallSha) '' 'application/pdf'

$metaShaMissing = Get-CompleteMeta (New-BaseMeta 'auto_cache' 314572800 1) @('demo.mp4') @(314572800) @(1765000000000) @($null) '' ''
$metaCountMismatch = Get-CompleteMeta (New-BaseMeta 'on_demand' 12 2) @('notes.txt') @(12) @(1765000000000) @($null) '' ''
$metaByteMismatch = Get-CompleteMeta (New-BaseMeta 'on_demand' 13 1) @('notes.txt') @(12) @(1765000000000) @($null) '' ''
$metaNestedName = Get-CompleteMeta (New-BaseMeta 'on_demand' 12 1) @('sub/notes.txt') @(12) @(1765000000000) @($null) '' ''
$metaExtensionMismatch = Get-CompleteMeta (New-BaseMeta 'on_demand' 12 1) @('notes.txt') @(12) @(1765000000000) @($null) '.pdf' ''
$metaUnknownMode = Get-CompleteMeta (New-BaseMeta 'push_everything' 12 1) @('notes.txt') @(12) @(1765000000000) @($null) '' ''
$metaExpired = Get-CompleteMeta (New-BaseMeta 'on_demand' 12 1) @('notes.txt') @(12) @(1765000000000) @($null) '' ''
$metaExpired['created_unix_ms'] = 1700000000000
$metaExpired['expires_unix_ms'] = 1700000100000
$metaReservedName = Get-CompleteMeta (New-BaseMeta 'on_demand' 12 1) @('CON') @(12) @(1765000000000) @($null) '' ''
$metaDigestTampered = Get-CompleteMeta (New-BaseMeta 'on_demand' 12 1) @('notes.txt') @(12) @(1765000000000) @($null) '' ''
$metaDigestTampered['meta_digest'] = ('0' * 64)

$metaCases = @(
    [ordered]@{ name = 'ok-on-demand-large-first'; meta = $metaValid1; expect = [ordered]@{ ok = $true; reason = '' } },
    [ordered]@{ name = 'ok-auto-cache-with-digests'; meta = $metaValid2; expect = [ordered]@{ ok = $true; reason = '' } },
    [ordered]@{ name = 'ok-manual-unicode-name'; meta = $metaValid3; expect = [ordered]@{ ok = $true; reason = '' } },
    [ordered]@{ name = 'refuse-auto-cache-without-digest'; meta = $metaShaMissing; expect = [ordered]@{ ok = $false; reason = 'sha_missing' } },
    [ordered]@{ name = 'refuse-file-count-mismatch'; meta = $metaCountMismatch; expect = [ordered]@{ ok = $false; reason = 'files_mismatch' } },
    [ordered]@{ name = 'refuse-total-bytes-mismatch'; meta = $metaByteMismatch; expect = [ordered]@{ ok = $false; reason = 'bytes_mismatch' } },
    [ordered]@{ name = 'refuse-nested-name'; meta = $metaNestedName; expect = [ordered]@{ ok = $false; reason = 'name_not_flat' } },
    [ordered]@{ name = 'refuse-extension-mismatch'; meta = $metaExtensionMismatch; expect = [ordered]@{ ok = $false; reason = 'extension_mismatch' } },
    [ordered]@{ name = 'refuse-unknown-mode'; meta = $metaUnknownMode; expect = [ordered]@{ ok = $false; reason = 'mode_unknown' } },
    [ordered]@{ name = 'refuse-expired-clip'; meta = $metaExpired; expect = [ordered]@{ ok = $false; reason = 'clip_expired' } },
    [ordered]@{ name = 'refuse-reserved-device-name'; meta = $metaReservedName; expect = [ordered]@{ ok = $false; reason = 'reserved_name' } },
    [ordered]@{ name = 'refuse-tampered-digest'; meta = $metaDigestTampered; expect = [ordered]@{ ok = $false; reason = 'meta_digest_mismatch' } }
)

$metaDoc = [ordered]@{
    protocol = 'file-transfer/3'
    frame    = 'FILE_CLIP_META (type 26)'
    digest   = [ordered]@{
        algorithm = 'SHA-256 over the UTF-8 bytes of the lines joined by U+000A, lowercase hex'
        line      = '<entry_index> US relative_name US extension US mime_type US size US modified_unix_ms US sha256'
        separator = 'US = U+001F'
        note      = 'The digest covers the whole file table in order; an edited table must be refused before any bytes move.'
    }
    validation_order = @('protocol', 'clip_id', 'transfer_mode', 'expires_unix_ms', 'files', 'file count limit', 'total_files', 'total_bytes', 'chunk_size', 'transfer size limit', 'each file', 'sum of sizes')
    limits   = [ordered]@{ maximum_files = 20000; maximum_file_bytes = 21474836480; maximum_transfer_bytes = 53687091200; minimum_chunk_size = 65536; maximum_chunk_size = 4194304 }
    now_unix_ms = 1790000100000
    cases    = $metaCases
}


$outDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

# ---------------------------------------------------------------------------------------------
# 配对证明向量（pair-proof-cases.json）
#
# client 使用 $keys.recipient，server 使用 $keys.ephemeral。
# pairing_key = SHA-256(raw_z || "clipman-pair/1")，等价于 CNG DeriveKeyFromHash(..., "clipman-pair/1")。
# proof = Base64(HMAC-SHA256(pairing_key, "clipman-pair/1|<role>|<code>|<client_pin>|<server_pin>"))。
# ---------------------------------------------------------------------------------------------
$pairDomain = 'clipman-pair/1'
$pairDomainBytes = [System.Text.Encoding]::UTF8.GetBytes($pairDomain)
$expectedRawZHex = 'ccfc261f58193c98ca4ad4a53bbac6f0ee29bc4d48438090446908622ca79af6'
$expectedPairingKeyHex = 'd762a1c84064bf307efe5c246a642fdaa70ab185285571e38b315ee68bbd9291'

$clientEcdh = [System.Security.Cryptography.ECDiffieHellman]::Create($recipientPrivate)
$serverPub = [System.Security.Cryptography.ECDiffieHellman]::Create($ephemeralPublic)
try {
    $pairingKeyClient = $clientEcdh.DeriveKeyFromHash($serverPub.PublicKey, $hashAlgorithm, $null, $pairDomainBytes)
} finally {
    $clientEcdh.Dispose(); $serverPub.Dispose()
}

$serverEcdh = [System.Security.Cryptography.ECDiffieHellman]::Create($ephemeralPrivate)
$clientPub = [System.Security.Cryptography.ECDiffieHellman]::Create($recipientPublic)
try {
    $pairingKeyServer = $serverEcdh.DeriveKeyFromHash($clientPub.PublicKey, $hashAlgorithm, $null, $pairDomainBytes)
} finally {
    $serverEcdh.Dispose(); $clientPub.Dispose()
}

$pairingKeyHex = (($pairingKeyClient | ForEach-Object { $_.ToString('x2') }) -join '')
$pairingKeyServerHex = (($pairingKeyServer | ForEach-Object { $_.ToString('x2') }) -join '')
if ($pairingKeyHex -ne $pairingKeyServerHex) {
    throw 'Pairing ECDH agreement disagreed between client and server.'
}
if ($pairingKeyHex -ne $expectedPairingKeyHex) {
    throw "Pairing key mismatch: expected $expectedPairingKeyHex, got $pairingKeyHex"
}

# raw_z_hex is the raw ECDH X coordinate verified independently; confirm SHA-256(raw_z || domain) matches.
$rawZBytes = Get-HexBytes $expectedRawZHex
$rawPlusDomain = New-Object byte[] ($rawZBytes.Length + $pairDomainBytes.Length)
[Array]::Copy($rawZBytes, 0, $rawPlusDomain, 0, $rawZBytes.Length)
[Array]::Copy($pairDomainBytes, 0, $rawPlusDomain, $rawZBytes.Length, $pairDomainBytes.Length)
if ((Get-Sha256Hex $rawPlusDomain) -ne $pairingKeyHex) {
    throw 'SHA-256(raw_z || clipman-pair/1) disagreed with DeriveKeyFromHash.'
}

$clientPin = '11' * 32
$serverPin = '22' * 32
$pairSpecs = @(
    [ordered]@{ name = 'pair-request-client'; role = 'c2s'; code = '' },
    [ordered]@{ name = 'pair-request-server'; role = 's2c'; code = '' },
    [ordered]@{ name = 'pair-code-client'; role = 'c2s'; code = '482913' },
    [ordered]@{ name = 'pair-code-server'; role = 's2c'; code = '482913' }
)

$pairProofCases = New-Object System.Collections.ArrayList
$pairHmac = [System.Security.Cryptography.HMACSHA256]::new([byte[]]$pairingKeyClient)
try {
    foreach ($spec in $pairSpecs) {
        $binding = "$pairDomain|$($spec.role)|$($spec.code)|$clientPin|$serverPin"
        $proofB64 = [Convert]::ToBase64String($pairHmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($binding)))
        [void]$pairProofCases.Add([ordered]@{
            name       = $spec.name
            role       = $spec.role
            code       = $spec.code
            client_pin = $clientPin
            server_pin = $serverPin
            proof      = $proofB64
        })
    }
} finally {
    $pairHmac.Dispose()
}

$pairProofDoc = [ordered]@{
    protocol        = 'file-transfer/1'
    domain          = $pairDomain
    raw_z_hex       = $expectedRawZHex
    pairing_key_hex = $pairingKeyHex
    keys            = [ordered]@{
        client = $keys.recipient
        server = $keys.ephemeral
    }
    cases           = $pairProofCases
}

Write-TextFile (Join-Path $outDir 'filter-cases.json') ($filterDoc | ConvertTo-Json -Depth 12)
Write-TextFile (Join-Path $outDir 'v3-meta-cases.json') ($metaDoc | ConvertTo-Json -Depth 12)
Write-TextFile (Join-Path $outDir 'pair-proof-cases.json') ($pairProofDoc | ConvertTo-Json -Depth 12)

Write-Output 'wrote filter-cases.json'
Write-Output 'wrote v3-meta-cases.json'
Write-Output 'wrote pair-proof-cases.json'

# Cut 确认向量（cut-confirm-cases.json）：FILE_CLIP_META 的可选 operation 与帧 28 回执。
$cutFiles = @(
    @{ entry_index = 0; relative_name = 'report.pdf'; extension = '.pdf'; mime_type = 'application/pdf'; size = 2048; modified_unix_ms = 1765000000000; sha256 = '' },
    @{ entry_index = 1; relative_name = 'archive.zip'; extension = '.zip'; mime_type = 'application/zip'; size = 4096; modified_unix_ms = 1765000001000; sha256 = '' }
)
$cutLines = @()
for ($i = 0; $i -lt $cutFiles.Count; $i++) {
    $f = $cutFiles[$i]
    $cutLines += ("$i" + $US + $f.relative_name + $US + $f.extension + $US + $f.mime_type + $US + $f.size + $US + $f.modified_unix_ms + $US + $f.sha256)
}
$cutDigest = Get-Sha256Hex ([System.Text.Encoding]::UTF8.GetBytes(($cutLines -join $LF)))
$cutMeta = [ordered]@{
    protocol = 'file-transfer/3'; clip_id = '0123456789abcdef0123456789abcdef'
    source_device_id = 'did:clipman:cert:0123456789abcdef0123456789abcdef'
    created_unix_ms = 1790000000000; expires_unix_ms = 179000864000000
    transfer_mode = 'on_demand'; operation = 'cut'; total_files = 2; total_bytes = 6144
    chunk_size = 4194304; files = $cutFiles; meta_digest = $cutDigest
}
$cutDoc = [ordered]@{
    protocol = 'file-transfer/3'; frame = 'FILE_CLIP_CUT_CONFIRM (type 28)'
    meta_operation = [ordered]@{ field = 'operation'; allowed = @('copy', 'cut'); default_when_absent = 'copy'; omitted_for = 'copy'; validation_step_after = 'transfer_mode'; refusal_reason = 'operation_not_supported' }
    confirmation = [ordered]@{ protocol = 'file-transfer/3'; clip_id = $cutMeta.clip_id; confirmed = $true; entries = @(
        [ordered]@{ entry_index = 0; sha256 = ('a' * 64); size = 2048 },
        [ordered]@{ entry_index = 1; sha256 = ('b' * 64); size = 4096 }
    ) }
    rules = @(
        'The receiver sends FILE_CLIP_CUT_CONFIRM only after every announced file passed its whole-file digest and was committed to the cache.',
        'The sender verifies clip_id, entry order, sizes, and source digests before moving any source file to the system Trash.',
        'A missing, rejected, or mismatched receipt leaves every source file untouched.',
        'Trash moves are journalled; a failure restores already-trashed files or records that rollback failed.'
    )
    reason_codes = @('operation_not_supported','cut_not_confirmed','cut_entries_mismatch','cut_digest_mismatch','cut_source_changed','cut_trash_failed','cut_rollback_failed')
    cases = @(
        [ordered]@{ name = 'other-device-manifest-keeps-cut'; meta = $cutMeta; expect = [ordered]@{ ok = $true; reason = ''; digest = $cutDigest } },
        [ordered]@{ name = 'refuse-unknown-operation'; meta = $cutMeta; expect = [ordered]@{ ok = $false; reason = 'operation_not_supported' } },
        [ordered]@{ name = 'refuse-entries-mismatch'; confirmation = [ordered]@{ protocol = 'file-transfer/3'; clip_id = $cutMeta.clip_id; confirmed = $true; entries = @([ordered]@{ entry_index = 0; sha256 = ('a' * 64); size = 2048 }) }; expected_conflict = 'cut_entries_mismatch' },
        [ordered]@{ name = 'refuse-unconfirmed-receipt'; confirmation = [ordered]@{ protocol = 'file-transfer/3'; clip_id = $cutMeta.clip_id; confirmed = $false; entries = @(); reason = 'commit_failed' }; expected_conflict = 'cut_not_confirmed' }
    )
}
Write-TextFile (Join-Path $outDir 'cut-confirm-cases.json') ($cutDoc | ConvertTo-Json -Depth 12)
Write-Output 'wrote cut-confirm-cases.json'
