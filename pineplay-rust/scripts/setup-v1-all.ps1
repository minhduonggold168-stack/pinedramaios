#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$SkipSelfTest
)

$ErrorActionPreference = "Continue"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PineRoot = Split-Path -Parent $ScriptDir
$RuntimeRoot = Join-Path $env:LOCALAPPDATA "PinePlay"
$BinDir = Join-Path $RuntimeRoot "bin"
$RuntimeDir = Join-Path $RuntimeRoot "runtime"
$OutputsDir = Join-Path $RuntimeRoot "outputs"
$ProfilesDir = Join-Path $RuntimeRoot "webview-profiles"
$VenvDir = Join-Path $RuntimeDir ".venv"
$BrowserVenvDir = Join-Path $RuntimeDir ".venv-browser"
$ScultaExe = Join-Path $BinDir "sculta.exe"

Write-Host "=== PinePlay v1.0.0 — One-Click System Setup ===" -ForegroundColor Cyan

# 1. Create canonical runtime structure under %LOCALAPPDATA%\PinePlay\
foreach ($dir in @($RuntimeRoot, $BinDir, $RuntimeDir, $OutputsDir, $ProfilesDir)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
}
Write-Host "[OK] Runtime folders ready at $RuntimeRoot" -ForegroundColor Green

$Status = [ordered]@{}

# 2. Ollama environment variables + num_batch 128 in Modelfile
Write-Host "`n--- [1/6] Ollama Environment & Modelfile (RTX 3050 4GB safe) ---" -ForegroundColor Cyan
foreach ($kv in @{
    "OLLAMA_FLASH_ATTENTION" = "0"
    "OLLAMA_NUM_PARALLEL" = "1"
    "OLLAMA_MAX_LOADED_MODELS" = "1"
}.GetEnumerator()) {
    [Environment]::SetEnvironmentVariable($kv.Key, $kv.Value, "Process")
    [Environment]::SetEnvironmentVariable($kv.Key, $kv.Value, "User")
    Write-Host ("[OK] Set {0}={1}" -f $kv.Key, $kv.Value) -ForegroundColor Green
}

$Modelfile = "D:\pine\9bv2\Modelfile"
if (Test-Path $Modelfile) {
    $mfContent = Get-Content $Modelfile -Raw
    if ($mfContent -notmatch "(?m)^\s*PARAMETER\s+num_batch\s+") {
        $updated = $mfContent -replace "(?m)^(PARAMETER\s+num_ctx\s+\d+\s*)$", "`$1`r`nPARAMETER num_batch 128"
        if ($updated -eq $mfContent) {
            $updated = $mfContent + "`r`nPARAMETER num_batch 128`r`n"
        }
        Set-Content -Path $Modelfile -Value $updated -Encoding UTF8
        Write-Host "[OK] Added PARAMETER num_batch 128 to $Modelfile" -ForegroundColor Green
        if (Get-Command ollama -ErrorAction SilentlyContinue) {
            Write-Host "Re-syncing pinecore-9b-v2 in Ollama..."
            Push-Location "D:\pine\9bv2"
            ollama create pinecore-9b-v2 -f Modelfile 2>&1 | Select-Object -Last 5
            Pop-Location
        }
    } else {
        Write-Host "[OK] $Modelfile already includes PARAMETER num_batch" -ForegroundColor Green
    }
}
$ollamaList = if (Get-Command ollama -ErrorAction SilentlyContinue) { (ollama list 2>&1 | Out-String) } else { "" }
$Status["Ollama (pinecore-9b-v2)"] = if ($ollamaList -match "pinecore-9b-v2") { "OK" } else { "WARN (model missing)" }

# 3. Sculta 3D sidecar into %LOCALAPPDATA%\PinePlay\bin\sculta.exe
Write-Host "`n--- [2/6] Sculta 3D Sidecar ---" -ForegroundColor Cyan
$LocalDevSculta = Join-Path $PineRoot "bin\sculta.exe"
if ((Test-Path $LocalDevSculta) -and (-not (Test-Path $ScultaExe))) {
    Copy-Item -Path $LocalDevSculta -Destination $ScultaExe -Force
    Write-Host "[OK] Copied existing sculta.exe from $LocalDevSculta -> $ScultaExe" -ForegroundColor Green
} elseif (-not (Test-Path $ScultaExe)) {
    try {
        $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/wrong-nebula/sculta/releases/latest" -Headers @{ "User-Agent" = "PinePlay-Setup/1.0.0" }
        $zipAsset = $rel.assets | Where-Object { $_.name -eq "sculta-windows-x86_64.zip" } | Select-Object -First 1
        $shaAsset = $rel.assets | Where-Object { $_.name -eq "sculta-windows-x86_64.sha256" } | Select-Object -First 1
        if ($zipAsset) {
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("pine_sculta_" + [Guid]::NewGuid().ToString("N"))
            New-Item -ItemType Directory -Force -Path $tmp | Out-Null
            try {
                $zp = Join-Path $tmp $zipAsset.name
                Invoke-WebRequest -Uri $zipAsset.browser_download_url -OutFile $zp -UseBasicParsing
                if ($shaAsset) {
                    $sp = Join-Path $tmp $shaAsset.name
                    Invoke-WebRequest -Uri $shaAsset.browser_download_url -OutFile $sp -UseBasicParsing
                    $matchLine = (Get-Content $sp) | Where-Object { $_ -match "(?:^|\s)$([regex]::Escape($zipAsset.name))$" } | Select-Object -First 1
                    $exp = (($matchLine.Trim()) -split "\s+")[0].ToUpperInvariant()
                    $act = (Get-FileHash -Path $zp -Algorithm SHA256).Hash.ToUpperInvariant()
                    if ($exp -and $act -ne $exp) { throw "SHA-256 mismatch ($act != $exp)" }
                    Write-Host "[OK] Sculta SHA-256 verified: $act" -ForegroundColor Green
                }
                Expand-Archive -Path $zp -DestinationPath "$tmp\ext" -Force
                $exe = Get-ChildItem -Path "$tmp\ext" -Filter "sculta.exe" -Recurse | Select-Object -First 1
                if ($exe) { Copy-Item $exe.FullName -Destination $ScultaExe -Force }
            } finally {
                Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {
        Write-Host "[WARN] Sculta download failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}
$Status["Sculta 3D"] = if (Test-Path $ScultaExe) { "OK ($ScultaExe)" } else { "MISSING" }

# 4. Install uv + Python 3.13 venv + pine-media-worker + Windows-MCP + stealth-browser-mcp
Write-Host "`n--- [3/6] uv & Python 3.13 AI/MCP Runtime ---" -ForegroundColor Cyan
$uvCmd = Get-Command uv -ErrorAction SilentlyContinue
if (-not $uvCmd) {
    $uvCandidate = Join-Path $env:USERPROFILE ".local\bin\uv.exe"
    if (-not (Test-Path $uvCandidate)) {
        try {
            if (Get-Command winget -ErrorAction SilentlyContinue) {
                Write-Host "Installing uv via winget..."
                winget install --id astral-sh.uv --accept-package-agreements --accept-source-agreements --silent | Out-Null
            }
        } catch {}
    }
    if (-not (Get-Command uv -ErrorAction SilentlyContinue) -and (-not (Test-Path $uvCandidate))) {
        try {
            Write-Host "Installing uv via astral.sh PowerShell installer..."
            irm https://astral.sh/uv/install.ps1 | iex
        } catch {
            Write-Host "[WARN] Could not install uv: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    if (Test-Path $uvCandidate) {
        $env:PATH = "$(Split-Path $uvCandidate);$env:PATH"
    }
    $uvCmd = Get-Command uv -ErrorAction SilentlyContinue
}

$VenvPy = Join-Path $VenvDir "Scripts\python.exe"
if ($uvCmd) {
    Write-Host "[OK] uv: $($uvCmd.Source)" -ForegroundColor Green
    if (-not (Test-Path $VenvPy)) {
        Write-Host "Creating Python 3.13 virtual environment at $VenvDir..."
        & $uvCmd.Source venv --python 3.13 $VenvDir 2>&1 | Select-Object -Last 5
    }
    if (Test-Path $VenvPy) {
        Write-Host "Installing edge-tts, aiohttp, pillow, and pine-media-worker..."
        $workerDir = Join-Path $PineRoot "python-worker"
        if (Test-Path (Join-Path $workerDir "pyproject.toml")) {
            & $uvCmd.Source pip install --python $VenvPy "edge-tts>=7.0.0" "aiohttp>=3.9.0" "pillow>=10.0.0" -e $workerDir 2>&1 | Select-Object -Last 5
        } else {
            & $uvCmd.Source pip install --python $VenvPy "edge-tts>=7.0.0" "aiohttp>=3.9.0" "pillow>=10.0.0" 2>&1 | Select-Object -Last 5
        }

        Write-Host "Installing windows-mcp (CursorTouch/Windows-MCP, Py 3.13 compatible pin 0.8.5)..."
        & $uvCmd.Source pip install --python $VenvPy "windows-mcp==0.8.5" 2>&1 | Select-Object -Last 5
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[WARN] windows-mcp==0.8.5 failed; trying git latest..." -ForegroundColor Yellow
            & $uvCmd.Source pip install --python $VenvPy "git+https://github.com/CursorTouch/Windows-MCP.git" 2>&1 | Select-Object -Last 5
        }

        Write-Host "Installing stealth-browser-mcp..."
        if (-not (Test-Path (Join-Path $BrowserVenvDir "Scripts\python.exe"))) {
            & $uvCmd.Source venv --python 3.13 $BrowserVenvDir 2>&1 | Select-Object -Last 3
        }
        $BrowserPy = Join-Path $BrowserVenvDir "Scripts\python.exe"
        if (Test-Path $BrowserPy) {
            & $uvCmd.Source pip install --python $BrowserPy "git+https://github.com/vibheksoni/stealth-browser-mcp.git" 2>&1 | Select-Object -Last 5
        }
    }
} else {
    Write-Host "[WARN] uv unavailable; skipping Python venv setup." -ForegroundColor Yellow
}

$hasEdgeTts = $false
if (Test-Path $VenvPy) {
    & $VenvPy -c "import edge_tts" 2>$null
    $hasEdgeTts = ($LASTEXITCODE -eq 0)
}
$Status["Python Worker + Edge-TTS"] = if ($hasEdgeTts) { "OK" } else { "WARN" }
$Status["Windows-MCP"] = if (Test-Path (Join-Path $VenvDir "Scripts\windows-mcp.exe")) { "OK" } else { "WARN (missing exe)" }
$Status["Stealth-Browser-MCP"] = if ((Test-Path (Join-Path $BrowserVenvDir "Scripts\stealth-browser-mcp.exe")) -or (Test-Path (Join-Path $BrowserVenvDir "Scripts\browserstealthmcp.exe"))) { "OK" } else { "WARN (optional)" }

# 5. Check optional tools & WSL2/Docker for Lightpanda
Write-Host "`n--- [4/6] Checking Media & Optional Tools ---" -ForegroundColor Cyan
$Status["FFmpeg / FFprobe"] = if ((Get-Command ffmpeg -ErrorAction SilentlyContinue) -and (Get-Command ffprobe -ErrorAction SilentlyContinue)) { "OK" } else { "MISSING" }
$Status["fframes"] = if (Get-Command fframes -ErrorAction SilentlyContinue) { "OK" } else { "OPTIONAL (SVG fallback)" }
$Status["PhotoCraft / FilmCraft"] = if ((Get-Command photocraft -ErrorAction SilentlyContinue) -or (Get-Command filmcraft -ErrorAction SilentlyContinue)) { "OK" } else { "OPTIONAL (image_compose/pine-nle)" }
$Status["RustDesk"] = if ((Get-Command rustdesk -ErrorAction SilentlyContinue) -or (Test-Path "C:\Program Files\RustDesk\rustdesk.exe")) { "OK" } else { "OPTIONAL" }

$hasWsl = $false
if (Get-Command wsl -ErrorAction SilentlyContinue) {
    $wOut = (wsl -l -q 2>&1 | Out-String)
    if ($LASTEXITCODE -eq 0 -and $wOut.Trim().Length -gt 0 -and $wOut -notmatch "not installed") {
        $hasWsl = $true
    }
}
$hasDocker = [bool](Get-Command docker -ErrorAction SilentlyContinue)
$Status["Lightpanda (WSL2/Docker)"] = if ($hasWsl -or $hasDocker) { "AVAILABLE" } else { "OPTIONAL (fallback stealth-browser)" }

# 6. Self-Test
Write-Host "`n--- [5/6] Running Self-Tests ---" -ForegroundColor Cyan
if (-not $SkipSelfTest) {
    if (Test-Path $ScultaExe) {
        $specFirst = (& $ScultaExe spec 2>&1 | Select-Object -First 1)
        Write-Host "[SELF-TEST OK] Sculta: $specFirst" -ForegroundColor Green
    }
    if (Test-Path $VenvPy) {
        $workerDir = Join-Path $PineRoot "python-worker"
        $env:PYTHONPATH = $workerDir
        $stOut = & $VenvPy -m pine_media_worker --self-test --output-dir $OutputsDir 2>&1
        if ($LASTEXITCODE -eq 0 -and (Test-Path (Join-Path $OutputsDir "selftest_v1.mp4"))) {
            $mb = [Math]::Round((Get-Item (Join-Path $OutputsDir "selftest_v1.mp4")).Length / 1KB, 1)
            Write-Host "[SELF-TEST OK] pine-media-worker generated selftest_v1.mp4 ($mb KB)" -ForegroundColor Green
        } else {
            Write-Host "[SELF-TEST WARN] pine-media-worker: $($stOut | Select-Object -Last 3)" -ForegroundColor Yellow
        }
    }
    try {
        $tags = Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/tags" -TimeoutSec 5
        Write-Host ("[SELF-TEST OK] Ollama reachable ({0} model(s))" -f $tags.models.Count) -ForegroundColor Green
    } catch {
        Write-Host "[SELF-TEST WARN] Ollama unreachable at http://127.0.0.1:11434" -ForegroundColor Yellow
    }
}

Write-Host "`n--- [6/6] Setup Summary ---" -ForegroundColor Cyan
foreach ($entry in $Status.GetEnumerator()) {
    $color = if ($entry.Value -like "OK*" -or $entry.Value -eq "AVAILABLE") { "Green" } else { "Yellow" }
    Write-Host ("  {0,-28} : {1}" -f $entry.Key, $entry.Value) -ForegroundColor $color
}
