<#
生成 file-transfer/2 的共享测试向量。任何一端（C# / Swift / Go）都必须对同一份输出得到相同结论；
本脚本是这些数字的唯一来源，向量文件不允许手改。

用法：pwsh -File gen-v2-vectors.ps1
输出：offer-cases.json、stream-manifest-cases.json（与本脚本同目录）

清单摘要 manifest-digest/2 的行格式（与 06-direct-send-adr.md §3.5 一致）：
    line_i = <i> US <relative_path> US <type> US <size> US <is_dir ? "" : modified_unix>
    US = U+001F，行间用 U+000A 连接，摘要取 SHA-256 小写十六进制。
    <i> 是条目在**整张表**中的十进制序号（从 0 起），跨窗口连续。
#>

$ErrorActionPreference = 'Stop'
$US = [char]0x1F
$LF = [char]0x0A

function Get-DigestV2([object[]]$entries) {
    $lines = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $entries.Count; $i++) {
        $e = $entries[$i]
        $isDir = $e.type -eq 'directory'
        $size = if ($null -eq $e.size) { [int64]0 } else { [int64]$e.size }
        $tail = if ($isDir) { '' } else { [string]([int64]$e.modified_unix) }
        $lines.Add("$i$US$($e.relative_path)$US$($e.type)$US$size$US$tail")
    }
    $text = [string]::Join([string]$LF, $lines)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($bytes)
    }
    finally {
        $sha.Dispose()
    }
    return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Flip-LastChar([string]$hex) {
    $last = $hex.Substring($hex.Length - 1)
    $replacement = if ($last -eq '0') { '1' } else { '0' }
    return $hex.Substring(0, $hex.Length - 1) + $replacement
}

function New-Entry([string]$path, [string]$type, $size, $modifiedUnix) {
    $entry = [ordered]@{ relative_path = $path; type = $type }
    if ($type -ne 'directory') {
        $entry.size = [int64]$size
        $entry.modified_unix = [int64]$modifiedUnix
    }
    return $entry
}

# ---------------------------------------------------------------- OFFER 向量

$offerDefaults = [ordered]@{
    transfer_id      = '0123456789abcdef0123456789abcdef'
    operation        = 'copy'
    payload          = 'files'
    layout           = 'single_root'
    root_name        = '资料'
    top_level        = @('资料')
    entries_estimate = 12
    bytes_estimate   = 1288490188
    chunk_size       = 4194304
    created_unix_ms  = 1790000000000
    expires_unix_ms  = 4102444800000
}

function New-OfferCase([string]$name, [hashtable]$overrides, [bool]$ok, [string]$reason) {
    $offer = [ordered]@{}
    foreach ($key in $offerDefaults.Keys) {
        # 逐键赋值而不是 if 表达式：if 的输出会被管道拆开，单元素数组会被压成标量，
        # 导致 top_level 变成一个字符串。
        if ($overrides.ContainsKey($key)) {
            $value = $overrides[$key]
        }
        else {
            $value = $offerDefaults[$key]
        }
        if ($value -is [array]) {
            $value = [object[]]$value
        }
        $offer[$key] = $value
    }
    $expect = [ordered]@{ ok = $ok }
    if (-not $ok) { $expect.reason = $reason }
    return [ordered]@{ name = $name; offer = $offer; expect = $expect }
}

$offerCases = @(
    New-OfferCase 'ok-single-root' @{} $true ''
    New-OfferCase 'ok-flat-multi-top' @{ layout = 'flat'; root_name = '报告.pdf'; top_level = @('报告.pdf', '图片') } $true ''
    New-OfferCase 'ok-estimates-null' @{ entries_estimate = $null; bytes_estimate = $null } $true ''
    New-OfferCase 'reject-payload-text' @{ payload = 'text' } $false 'payload_not_supported'
    New-OfferCase 'reject-payload-unknown' @{ payload = 'files+text' } $false 'payload_not_supported'
    New-OfferCase 'reject-layout-unknown' @{ layout = 'nested' } $false 'layout_not_supported'
    New-OfferCase 'reject-root-traversal' @{ root_name = '../etc'; top_level = @('../etc') } $false 'path_traversal'
    New-OfferCase 'reject-root-reserved' @{ root_name = 'CON'; top_level = @('CON') } $false 'reserved_name'
    New-OfferCase 'reject-root-blank' @{ root_name = ''; top_level = @('') } $false 'blank_name'
    New-OfferCase 'reject-root-trailing-dot' @{ root_name = '资料.'; top_level = @('资料.') } $false 'trailing_dot_or_space'
    New-OfferCase 'reject-root-separator' @{ root_name = '资料/子'; top_level = @('资料/子') } $false 'wrong_separator'
    New-OfferCase 'reject-chunk-too-small' @{ chunk_size = 32768 } $false 'chunk_size_out_of_range'
    New-OfferCase 'reject-chunk-too-large' @{ chunk_size = 8388608 } $false 'chunk_size_out_of_range'
    New-OfferCase 'reject-expired' @{ created_unix_ms = 1764900000000; expires_unix_ms = 1765000000000 } $false 'offer_expired'
    New-OfferCase 'reject-too-many-entries' @{ entries_estimate = 250000 } $false 'too_many_entries'
)

$offerDoc = [ordered]@{
    protocol      = 'file-transfer/2'
    frame         = 'OFFER (type 16)'
    validated_at  = 'B 侧收到 OFFER 时，按 06-direct-send-adr.md §3.3 的顺序校验'
    defaults      = $offerDefaults
    reason_source = '自报名称/路径类 reason 复用 src/FileTransferPathPolicy.cs 的词汇，不新增同义词'
    cases         = $offerCases
}

# ---------------------------------------------------------- 清单窗口 向量

# 基础表：2 目录 + 2 文件（其中一个是 0 字节），用于大多数用例
$tableA = @(
    (New-Entry '资料' 'directory' $null $null)
    (New-Entry '资料/空目录' 'directory' $null $null)
    (New-Entry '资料/alpha.txt' 'file' 3 1765000000)
    (New-Entry '资料/中文 名称.txt' 'file' 0 1765000001)
)
$digestA = Get-DigestV2 $tableA

$casesManifest = New-Object System.Collections.Generic.List[object]

# 1) 正常两窗口
$casesManifest.Add([ordered]@{
    name       = 'windows-ok'
    layout     = 'single_root'
    root_name  = '资料'
    windows    = @(
        [ordered]@{ window = 0; entries = @($tableA[0], $tableA[1], $tableA[2]) }
        [ordered]@{ window = 1; entries = @($tableA[3]) }
    )
    end        = [ordered]@{ total_files = 2; total_directories = 2; total_bytes = 3; windows = 2; manifest_digest = $digestA }
    expect     = [ordered]@{ ok = $true }
})

# 2) 同一张表、不同切窗方式 → 摘要必须相同（摘要覆盖扁平表，不按窗口分组）
$casesManifest.Add([ordered]@{
    name       = 'window-split-invariant'
    layout     = 'single_root'
    root_name  = '资料'
    windows    = @(
        [ordered]@{ window = 0; entries = @($tableA[0]) }
        [ordered]@{ window = 1; entries = @($tableA[1], $tableA[2], $tableA[3]) }
    )
    end        = [ordered]@{ total_files = 2; total_directories = 2; total_bytes = 3; windows = 2; manifest_digest = $digestA }
    expect     = [ordered]@{ ok = $true }
    note       = '与 windows-ok 同一张条目表，逐条结论与摘要都必须一致'
})

# 3) 子项先于父目录
$casesManifest.Add([ordered]@{
    name       = 'parent-after-child'
    layout     = 'single_root'
    root_name  = '资料'
    windows    = @(
        [ordered]@{ window = 0; entries = @($tableA[2], $tableA[0]) }
    )
    end        = [ordered]@{ total_files = 1; total_directories = 1; total_bytes = 3; windows = 1; manifest_digest = (Get-DigestV2 @($tableA[2], $tableA[0])) }
    expect     = [ordered]@{ ok = $false; reason = 'parent_directory_missing' }
})

# 4) 跨窗口重复路径
$casesManifest.Add([ordered]@{
    name       = 'duplicate-across-windows'
    layout     = 'single_root'
    root_name  = '资料'
    windows    = @(
        [ordered]@{ window = 0; entries = @($tableA[0], $tableA[2]) }
        [ordered]@{ window = 1; entries = @($tableA[2]) }
    )
    end        = [ordered]@{ total_files = 2; total_directories = 1; total_bytes = 6; windows = 2; manifest_digest = (Get-DigestV2 @($tableA[0], $tableA[2], $tableA[2])) }
    expect     = [ordered]@{ ok = $false; reason = 'duplicate_path' }
})

# 5) 摘要被篡改
$casesManifest.Add([ordered]@{
    name       = 'digest-mismatch'
    layout     = 'single_root'
    root_name  = '资料'
    windows    = @(
        [ordered]@{ window = 0; entries = @($tableA[0], $tableA[1], $tableA[2]) }
        [ordered]@{ window = 1; entries = @($tableA[3]) }
    )
    end        = [ordered]@{ total_files = 2; total_directories = 2; total_bytes = 3; windows = 2; manifest_digest = (Flip-LastChar $digestA) }
    expect     = [ordered]@{ ok = $false; reason = 'manifest_digest_mismatch' }
})

# 6) 计数与条目表不一致
$casesManifest.Add([ordered]@{
    name       = 'counters-mismatch'
    layout     = 'single_root'
    root_name  = '资料'
    windows    = @(
        [ordered]@{ window = 0; entries = @($tableA[0], $tableA[1], $tableA[2]) }
        [ordered]@{ window = 1; entries = @($tableA[3]) }
    )
    end        = [ordered]@{ total_files = 3; total_directories = 2; total_bytes = 3; windows = 2; manifest_digest = $digestA }
    expect     = [ordered]@{ ok = $false; reason = 'counters_mismatch' }
})

# 7) 0 字节文件单独成表（仍算 1 个 0 长度块，块数由 01-protocol.md §6 决定）
$tableZero = @( (New-Entry '空.txt' 'file' 0 1765000002) )
$casesManifest.Add([ordered]@{
    name       = 'zero-byte-only'
    layout     = 'flat'
    root_name  = '空.txt'
    windows    = @( [ordered]@{ window = 0; entries = @($tableZero[0]) } )
    end        = [ordered]@{ total_files = 1; total_directories = 0; total_bytes = 0; windows = 1; manifest_digest = (Get-DigestV2 $tableZero) }
    expect     = [ordered]@{ ok = $true }
    note       = '文件 0 字节；chunk_count 仍为 1，长度为 0'
})

# 8) 路径穿越
$tableTraversal = @( (New-Entry '../evil.txt' 'file' 1 1765000003) )
$casesManifest.Add([ordered]@{
    name       = 'entry-path-traversal'
    layout     = 'flat'
    root_name  = 'evil.txt'
    windows    = @( [ordered]@{ window = 0; entries = @($tableTraversal[0]) } )
    end        = [ordered]@{ total_files = 1; total_directories = 0; total_bytes = 1; windows = 1; manifest_digest = (Get-DigestV2 $tableTraversal) }
    expect     = [ordered]@{ ok = $false; reason = 'path_traversal' }
})

# 9) 反斜杠分隔
$tableSeparator = @( (New-Entry '资料\alpha.txt' 'file' 3 1765000004) )
$casesManifest.Add([ordered]@{
    name       = 'entry-wrong-separator'
    layout     = 'flat'
    root_name  = 'alpha.txt'
    windows    = @( [ordered]@{ window = 0; entries = @($tableSeparator[0]) } )
    end        = [ordered]@{ total_files = 1; total_directories = 0; total_bytes = 3; windows = 1; manifest_digest = (Get-DigestV2 $tableSeparator) }
    expect     = [ordered]@{ ok = $false; reason = 'wrong_separator' }
})

$manifestDoc = [ordered]@{
    protocol         = 'file-transfer/2'
    frames           = 'MANIFEST_PART (18) / MANIFEST_WINDOW_ACK (19) / MANIFEST_END (20)'
    digest_algorithm = [ordered]@{
        name        = 'manifest-digest/2'
        separator   = 'U+001F'
        line_break  = 'U+000A'
        line        = '<index_decimal> US <relative_path> US <type> US <size_decimal> US <is_dir ? "" : modified_unix_decimal>'
        index_scope = '整个任务内连续，从 0 起；跨窗口不重置'
        hash        = 'SHA-256(lowercase hex) over UTF-8 bytes of the joined lines'
        note        = '摘要覆盖扁平后的条目表，与窗口如何切分无关（见 window-split-invariant）'
    }
    cases            = $casesManifest
}

function Write-TextFile([string]$path, [string]$text) {
    # 显式 LF + 无 BOM：Windows 与 macOS 上重新生成必须得到逐字节相同的文件，
    # 否则"重新生成且 git diff 为空"这条自检在两端结论不同。
    $text = ($text -replace "`r`n", "`n")
    if (-not $text.EndsWith("`n")) { $text += "`n" }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($path, $text, $utf8)
}

$outDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$offerPath = Join-Path $outDir 'offer-cases.json'
$manifestPath = Join-Path $outDir 'stream-manifest-cases.json'

Write-TextFile $offerPath ($offerDoc | ConvertTo-Json -Depth 12)
Write-TextFile $manifestPath ($manifestDoc | ConvertTo-Json -Depth 12)

Write-Output "wrote $offerPath"
Write-Output "wrote $manifestPath"
Write-Output ("digestA = " + $digestA)
