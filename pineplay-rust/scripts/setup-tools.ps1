#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$SkipDownload
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$WorkspaceRoot = Split-Path -Parent $ScriptDir
$BinDir = Join-Path $WorkspaceRoot "bin"
$ScultaExe = Join-Path $BinDir "sculta.exe"

New-Item -ItemType Directory -Force -Path $BinDir | Out-Null

Write-Host "=== PinePlay Rust v0.8.2 — Setup & Toolchain Check ===" -ForegroundColor Cyan

function Check-Command {
    param([string]$Name)
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) {
        Write-Host ("[OK]   {0}: {1}" -f $Name, $cmd.Source) -ForegroundColor Green
        return $true
    }
    Write-Host ("[MISS] {0}" -f $Name) -ForegroundColor Yellow
    return $false
}

# 1. Download Sculta standalone sidecar (GPL-3.0 external binary, not statically linked)
if (-not $SkipDownload) {
    Write-Host "`n--- Checking Sculta 3D sidecar (wrong-nebula/sculta) ---" -ForegroundColor Cyan
    try {
        $release = Invoke-RestMethod `
            -Uri "https://api.github.com/repos/wrong-nebula/sculta/releases/latest" `
            -Headers @{ "User-Agent" = "PinePlay-Setup/0.8.2" }

        $zipAsset = $release.assets | Where-Object {
            $_.name -eq "sculta-windows-x86_64.zip" -and $_.name -notlike "sculta-server-*"
        } | Select-Object -First 1

        $shaAsset = $release.assets | Where-Object {
            $_.name -eq "sculta-windows-x86_64.sha256"
        } | Select-Object -First 1

        if (-not $zipAsset) {
            throw "Không tìm thấy gói sculta-windows-x86_64.zip trong release $($release.tag_name)."
        }

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("pineplay_sculta_" + [Guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
        try {
            $zipPath = Join-Path $tmpDir $zipAsset.name
            Write-Host "Downloading $($zipAsset.name) ($($release.tag_name))..."
            Invoke-WebRequest -Uri $zipAsset.browser_download_url -OutFile $zipPath -UseBasicParsing

            if ($shaAsset) {
                $shaPath = Join-Path $tmpDir $shaAsset.name
                Invoke-WebRequest -Uri $shaAsset.browser_download_url -OutFile $shaPath -UseBasicParsing
                $shaLines = Get-Content $shaPath
                $matchedLine = $shaLines | Where-Object { $_ -match "(?:^|\s)$([regex]::Escape($zipAsset.name))$" } | Select-Object -First 1
                if (-not $matchedLine) {
                    $matchedLine = $shaLines | Select-Object -First 1
                }
                $expectedHash = (($matchedLine.Trim()) -split "\s+")[0].ToUpperInvariant()
                $actualHash = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash.ToUpperInvariant()
                if ($expectedHash -and $actualHash -ne $expectedHash) {
                    throw "SHA-256 mismatch! Expected=$expectedHash Actual=$actualHash"
                }
                Write-Host "[OK]   SHA-256 verified: $actualHash" -ForegroundColor Green
            }

            $extractDir = Join-Path $tmpDir "extract"
            Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force
            $foundExe = Get-ChildItem -Path $extractDir -Filter "sculta.exe" -Recurse | Select-Object -First 1
            if (-not $foundExe) {
                throw "Không tìm thấy sculta.exe bên trong file zip."
            }
            Copy-Item -Path $foundExe.FullName -Destination $ScultaExe -Force
            Write-Host "[OK]   Installed sidecar: $ScultaExe" -ForegroundColor Green
        }
        finally {
            Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    catch {
        Write-Host "[WARN] Không tải được sculta.exe: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

if (Test-Path $ScultaExe) {
    $specLine = & $ScultaExe spec 2>&1 | Select-Object -First 1
    $sizeKB = [Math]::Round((Get-Item $ScultaExe).Length / 1KB, 1)
    Write-Host "[OK]   sculta.exe ready ($sizeKB KB) — $specLine" -ForegroundColor Green
} else {
    Write-Host "[MISS] sculta.exe chưa có tại $ScultaExe" -ForegroundColor Yellow
}

# 2. Core Media & AI Toolchain
Write-Host "`n--- Media & Local AI Toolchain ---" -ForegroundColor Cyan
Check-Command "ffmpeg" | Out-Null
Check-Command "ffprobe" | Out-Null
$hasFframes = Check-Command "fframes"
if (-not $hasFframes) {
    Write-Host "       Hint: Cài fframes (MIT) nếu muốn render trực tiếp CLI: https://github.com/dmtrKovalenko/fframes" -ForegroundColor DarkGray
}
$hasWhisper = Check-Command "whisper-cli"
if (-not $hasWhisper) {
    Write-Host "       Hint: whisper-cli là tùy chọn; pine-nle tự bỏ qua kèm cảnh báo rõ khi chưa cài." -ForegroundColor DarkGray
}

$hasOllama = Check-Command "ollama"
if ($hasOllama) {
    $flash = [Environment]::GetEnvironmentVariable("OLLAMA_FLASH_ATTENTION", "Process")
    if (-not $flash) { $flash = [Environment]::GetEnvironmentVariable("OLLAMA_FLASH_ATTENTION", "User") }
    Write-Host ("       OLLAMA_FLASH_ATTENTION = {0}" -f ($(if ($null -eq $flash -or $flash -eq "") { "(unset — khuyên đặt =0)" } else { $flash })))
    $models = ollama list 2>&1 | Out-String
    if ($models -match "pinecore-9b-v2") {
        Write-Host "[OK]   Ollama model pinecore-9b-v2 detected" -ForegroundColor Green
    } else {
        Write-Host "[MISS] Ollama chưa thấy model pinecore-9b-v2" -ForegroundColor Yellow
    }
}

# 3. Optional Integrations (ArtCraft MCP & RustDesk)
Write-Host "`n--- Optional Integrations ---" -ForegroundColor Cyan
foreach ($opt in @("photocraft", "filmcraft", "rustdesk")) {
    if (-not (Check-Command $opt)) {
        if ($opt -eq "rustdesk" -and (Test-Path "C:\Program Files\RustDesk\rustdesk.exe")) {
            Write-Host "[OK]   rustdesk: C:\Program Files\RustDesk\rustdesk.exe" -ForegroundColor Green
        }
    }
}
