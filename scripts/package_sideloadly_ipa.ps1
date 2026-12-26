<#
.SYNOPSIS
    Nhúng model GGUF thật vào PinePocket-v2-unsigned.ipa để cài 1 lần qua Sideloadly (Free Apple ID).
.DESCRIPTION
    Kiểm tra dung lượng ổ đĩa, đối chiếu SHA-256 của tệp .gguf, xóa _CodeSignature cũ,
    và chèn thẳng model vào Payload/PinePocket.app/BundledModels/<tên_file> với NoCompression
    (để iOS mở trực tiếp bằng mmap của llama.cpp mà không tốn thêm ~800 MB bộ nhớ).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$UnsignedIpa,

    [string]$ModelFile = "D:\PinePocket_v2_HF\gguf_out\pinepocket-v2-gemma3-1b-heretic-q4_k_m.gguf",

    [string]$ExpectedShaFile = "D:\PinePocket_v2_HF\gguf_out\SHA256SUMS.txt",

    [string]$OutIpa = "D:\PinePocket_v2_HF\PinePocket-v2-AllInOne-Sideloadly.ipa"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$ipaItem = Get-Item -LiteralPath $UnsignedIpa -ErrorAction Stop
$modelItem = Get-Item -LiteralPath $ModelFile -ErrorAction Stop
$modelName = $modelItem.Name

$outDir = Split-Path -Path $OutIpa -Parent
if ([string]::IsNullOrWhiteSpace($outDir)) {
    $outDir = (Get-Location).Path
}
if (-not (Test-Path -LiteralPath $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

# 1. Kiểm tra dung lượng trống ổ đĩa đích
$rootPath = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($outDir))
$drive = New-Object System.IO.DriveInfo($rootPath)
$freeBytes = [int64]$drive.AvailableFreeSpace
$freeGB = [math]::Round($freeBytes / 1GB, 2)
$requiredBytes = [int64]$ipaItem.Length + [int64]$modelItem.Length + (200L * 1MB)
$warnBytes = 2L * 1GB

if ($freeBytes -lt $warnBytes) {
    Write-Warning "Ổ đĩa $rootPath còn ít dung lượng trống ($freeGB GB < 2.00 GB)."
}
if ($freeBytes -lt $requiredBytes) {
    $reqGB = [math]::Round($requiredBytes / 1GB, 2)
    throw "Không đủ dung lượng trống trên $rootPath (còn $freeGB GB, cần tối thiểu $reqGB GB)."
}

# 2. Đối chiếu SHA-256 của tệp .gguf trước khi nhúng
if (-not [string]::IsNullOrWhiteSpace($ExpectedShaFile) -and (Test-Path -LiteralPath $ExpectedShaFile)) {
    Write-Host "[1/4] Đang đối chiếu SHA-256 của $modelName ..." -ForegroundColor Cyan
    $expectedHash = $null
    foreach ($line in Get-Content -LiteralPath $ExpectedShaFile) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
        if ($trimmed -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
            $lineHash = $Matches[1].ToLowerInvariant()
            $lineFile = [System.IO.Path]::GetFileName($Matches[2].Trim())
            if ($lineFile.Equals($modelName, [System.StringComparison]::OrdinalIgnoreCase)) {
                $expectedHash = $lineHash
                break
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($expectedHash)) {
        throw "Không tìm thấy mã SHA-256 của '$modelName' trong '$ExpectedShaFile'."
    }
    $actualHash = (Get-FileHash -LiteralPath $modelItem.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $expectedHash) {
        throw "LỆCH SHA-256! Thực tế=$actualHash | Kỳ vọng=$expectedHash"
    }
    Write-Host "  OK SHA-256 khớp: $actualHash" -ForegroundColor Green
} else {
    Write-Warning "Không tìm thấy tệp SHA256SUMS ($ExpectedShaFile), bỏ qua bước đối chiếu trước khi nhúng."
}

# 3. Sao chép IPA tạm, xóa _CodeSignature cũ, và chèn model NoCompression
$tmpIpa = Join-Path -Path $outDir -ChildPath (".tmp_" + [System.Guid]::NewGuid().ToString("N") + ".ipa")
$entryPath = "Payload/PinePocket.app/BundledModels/$modelName"

try {
    Write-Host "[2/4] Đang sao chép IPA nền và nhúng $modelName (NoCompression) ..." -ForegroundColor Cyan
    Copy-Item -LiteralPath $ipaItem.FullName -Destination $tmpIpa -Force

    $zip = [System.IO.Compression.ZipFile]::Open($tmpIpa, [System.IO.Compression.ZipArchiveMode]::Update)
    try {
        $infoPlist = $zip.GetEntry("Payload/PinePocket.app/Info.plist")
        if ($null -eq $infoPlist) {
            throw "IPA không hợp lệ: thiếu Payload/PinePocket.app/Info.plist"
        }

        # Xóa chữ ký cũ (_CodeSignature) và bản model cũ trùng tên nếu có để Sideloadly ký sạch từ đầu.
        $toRemove = @()
        foreach ($entry in $zip.Entries) {
            $normName = $entry.FullName.Replace('\', '/')
            if ($normName -like "Payload/PinePocket.app/_CodeSignature/*" -or
                $normName -eq "Payload/PinePocket.app/_CodeSignature" -or
                $normName -eq $entryPath) {
                $toRemove += $entry
            }
        }
        foreach ($oldEntry in $toRemove) {
            $oldEntry.Delete()
        }
        if ($toRemove.Count -gt 0) {
            Write-Host "  Đã dọn $($toRemove.Count) entry chữ ký/model cũ." -ForegroundColor DarkGray
        }

        $newEntry = $zip.CreateEntry($entryPath, [System.IO.Compression.CompressionLevel]::NoCompression)
        $outStream = $newEntry.Open()
        $inStream = [System.IO.File]::Open($modelItem.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            $buffer = New-Object byte[] (4 * 1024 * 1024)
            while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $outStream.Write($buffer, 0, $read)
            }
        } finally {
            $inStream.Dispose()
            $outStream.Dispose()
        }
    } finally {
        $zip.Dispose()
    }

    # Kiểm chứng lại entry vừa ghi trước khi chuyển thành tệp đích.
    $verifyZip = [System.IO.Compression.ZipFile]::OpenRead($tmpIpa)
    try {
        $embedded = $verifyZip.GetEntry($entryPath)
        if ($null -eq $embedded -or $embedded.Length -ne $modelItem.Length) {
            throw "Kiểm chứng thất bại: entry '$entryPath' thiếu hoặc sai kích thước."
        }
    } finally {
        $verifyZip.Dispose()
    }

    if (Test-Path -LiteralPath $OutIpa) {
        Remove-Item -LiteralPath $OutIpa -Force
    }
    Move-Item -LiteralPath $tmpIpa -Destination $OutIpa -Force
} catch {
    if (Test-Path -LiteralPath $tmpIpa) {
        Remove-Item -LiteralPath $tmpIpa -Force
    }
    throw
}

# 4. Tạo tệp .sha256 đi kèm và hướng dẫn Sideloadly
Write-Host "[3/4] Đang tính SHA-256 cho IPA All-in-One ..." -ForegroundColor Cyan
$outItem = Get-Item -LiteralPath $OutIpa
$outHash = (Get-FileHash -LiteralPath $OutIpa -Algorithm SHA256).Hash.ToLowerInvariant()
$shaOutPath = "$OutIpa.sha256"
Set-Content -LiteralPath $shaOutPath -Value "$outHash  $($outItem.Name)" -Encoding ASCII

$sizeMB = [math]::Round($outItem.Length / 1MB, 1)
Write-Host "[4/4] HOÀN TẤT: $OutIpa ($sizeMB MB)" -ForegroundColor Green
Write-Host "      SHA-256: $shaOutPath" -ForegroundColor Green
Write-Host ""
Write-Host "=== HƯỚNG DẪN CÀI LÊN IPHONE 11 QUA SIDELOADLY (3 BƯỚC) ===" -ForegroundColor Yellow
Write-Host "1. Cắm iPhone 11 vào PC, mở Sideloadly và kéo thả tệp:"
Write-Host "   $OutIpa"
Write-Host "2. Nhập Free Apple ID của bạn, nhấn Start để Sideloadly ký sạch và cài trọn bộ."
Write-Host "   (Lưu ý: iOS 16+ cần bật Chế độ nhà phát triển và Tin cậy chứng chỉ trong Cài đặt > Quản lý VPN & Thiết bị)."
Write-Host "3. Mở PinePocket -> sang Tab 2 (AI Cục bộ): model Built-in đã tự chọn và nạp thẳng bằng mmap, dùng offline ngay."
