<#
.SYNOPSIS
  0-token background watcher for PinePlay Studio PC fine-tuned model (`pineplay-pc-v1`).
  Polls Kaggle kernel status & Hugging Face repo every 60s (max 4 hours), deletes
  temporary Kaggle auth dataset when done/error, checks >= 13 GB free disk, downloads
  GGUF + Modelfile + SHA-256 + eval_report.json using curl.exe (Schannel), verifies
  SHA-256, runs `ollama create pineplay-pc-v1 -f Modelfile`, deletes temp `.gguf`,
  and runs 3 smoke tests. NEVER logs HF_TOKEN.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = "D:\_tmp_pineplay_model\watch_config.json",
    [int]$PollIntervalSec = 60,
    [int]$MaxHours = 4
)

$ErrorActionPreference = "Continue"

$WorkDir = Split-Path -Parent $ConfigPath
if (-not $WorkDir) { $WorkDir = "D:\_tmp_pineplay_model" }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$LogFile = Join-Path $WorkDir "watch.log"

function Write-WatchLog {
    param([string]$Message)
    # Never allow any accidental hf_/KGAT_ token substring in watch.log
    $safe = $Message -replace 'hf_[A-Za-z0-9]{12,}', '[REDACTED_HF]' -replace 'KGAT_[A-Za-z0-9_]{12,}', '[REDACTED_KG]'
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $safe"
    Add-Content -Path $LogFile -Value $line -Encoding Utf8
}

function Get-HfToken {
    $t = $env:HF_TOKEN
    if (-not $t) {
        $t = [Environment]::GetEnvironmentVariable("HF_TOKEN", "User")
    }
    return ($t + "").Trim()
}

function Remove-TempKaggleDataset {
    param([string]$DatasetId)
    if (-not $DatasetId) { return }
    if (-not (Get-Command kaggle -ErrorAction SilentlyContinue)) {
        Write-WatchLog "WARN: Cannot delete temp Kaggle dataset '$DatasetId' (kaggle CLI missing)."
        return
    }
    try {
        Write-WatchLog "Deleting temporary Kaggle auth dataset: $DatasetId"
        $out = (kaggle datasets delete -y $DatasetId 2>&1) -join " "
        Write-WatchLog "Delete output: $out"
        $verify = (kaggle datasets status $DatasetId 2>&1) -join " "
        if ($verify -match "404|not found|does not exist|error") {
            Write-WatchLog "VERIFIED: Temporary Kaggle auth dataset '$DatasetId' removed."
        } else {
            Write-WatchLog "WARN: Verify deletion status for '$DatasetId': $verify"
        }
    } catch {
        Write-WatchLog "WARN: Failed to delete temp Kaggle dataset '$DatasetId': $($_.Exception.Message)"
    }
}

function Test-HfArtifactsReady {
    param([string]$RepoId, [string]$GgufName, [string]$Token)
    try {
        $headers = @{}
        if ($Token) { $headers["Authorization"] = "Bearer $Token" }
        $info = Invoke-RestMethod -Uri "https://huggingface.co/api/models/$RepoId" -Headers $headers -TimeoutSec 20
        $files = @($info.siblings | ForEach-Object { $_.rfilename })
        $needed = @($GgufName, "Modelfile", "gguf_sha256.txt")
        $missing = @($needed | Where-Object { $files -notcontains $_ })
        return @{
            ok = ($missing.Count -eq 0)
            files = $files
            missing = $missing
        }
    } catch {
        return @{
            ok = $false
            files = @()
            missing = @("repo_unreachable")
            error = $_.Exception.Message
        }
    }
}

if (-not (Test-Path $ConfigPath)) {
    Write-WatchLog "ERROR: Config file missing: $ConfigPath"
    exit 1
}

$cfg = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$HfRepo = [string]$cfg.hf_repo
$GgufName = if ($cfg.gguf_filename) { [string]$cfg.gguf_filename } else { "pineplay-pc-gemma4-e4b-q4_k_m.gguf" }
$OllamaModel = if ($cfg.ollama_model) { [string]$cfg.ollama_model } else { "pineplay-pc-v1" }
$HfOnly = if ($null -ne $cfg.hf_only) { [bool]$cfg.hf_only } else { -not [bool]$cfg.kaggle_kernel_id }
$KernelId = if ($HfOnly) { "" } else { [string]$cfg.kaggle_kernel_id }
$AuthDatasetId = if ($HfOnly) { "" } else { [string]$cfg.kaggle_auth_dataset_id }
$HasKaggleCli = (-not $HfOnly) -and [bool](Get-Command kaggle -ErrorAction SilentlyContinue)
$ModeLabel = if ($HfOnly) { "hf_only" } else { "kaggle+hf" }

Write-WatchLog "Watcher started | mode=$ModeLabel | hf_repo=$HfRepo | gguf=$GgufName | target_ollama=$OllamaModel | kernel=$KernelId | max_hours=$MaxHours"

$MaxTicks = [int](($MaxHours * 3600) / $PollIntervalSec)
$QueuedSince = $null
$QueuedWarned = $false
$AuthDeleted = $false
$Ready = $false
$KernelTerminalError = $false

for ($tick = 1; $tick -le $MaxTicks; $tick++) {
    $hfToken = Get-HfToken
    $statusText = if ($HfOnly) { "hf_only" } else { "no_kernel_configured" }

    if ((-not $HfOnly) -and $KernelId -and $HasKaggleCli) {
        try {
            $statusText = ((kaggle kernels status $KernelId 2>&1) -join " ").Trim()
        } catch {
            $statusText = "status_err: $($_.Exception.Message)"
        }
        if ($statusText -match "(?i)queued") {
            if (-not $QueuedSince) { $QueuedSince = Get-Date }
            $qMin = [math]::Round(((Get-Date) - $QueuedSince).TotalMinutes, 1)
            if ($qMin -ge 30 -and -not $QueuedWarned) {
                Write-WatchLog "WARN: Kaggle kernel '$KernelId' has been QUEUED for $qMin minutes."
                $QueuedWarned = $true
            }
        } else {
            $QueuedSince = $null
        }
        if ($statusText -match "(?i)(error|failed|cancel)") {
            $KernelTerminalError = $true
        }
    }

    $hfCheck = Test-HfArtifactsReady -RepoId $HfRepo -GgufName $GgufName -Token $hfToken
    if ($hfCheck.ok) {
        Write-WatchLog "HF repo ready at tick $tick/$MaxTicks! All required files present."
        $Ready = $true
        if ($AuthDatasetId -and -not $AuthDeleted) {
            Remove-TempKaggleDataset -DatasetId $AuthDatasetId
            $AuthDeleted = $true
        }
        break
    }

    if ($KernelTerminalError -or ($statusText -match "(?i)complete")) {
        Write-WatchLog "Kernel terminal state at tick ${tick}: $statusText"
        if ($AuthDatasetId -and -not $AuthDeleted) {
            Remove-TempKaggleDataset -DatasetId $AuthDatasetId
            $AuthDeleted = $true
        }
        if ($KernelTerminalError) {
            Write-WatchLog "STOP: Kaggle kernel ended in error/cancelled and HF artifacts are incomplete (missing=$($hfCheck.missing -join ','))."
            exit 2
        }
        # Give HF up to 3 extra minutes if kernel just marked complete
        for ($retry = 1; $retry -le 3; $retry++) {
            Start-Sleep -Seconds 60
            $hfCheck2 = Test-HfArtifactsReady -RepoId $HfRepo -GgufName $GgufName -Token (Get-HfToken)
            if ($hfCheck2.ok) { $Ready = $true; break }
        }
        break
    }

    if ($tick -eq 1 -or ($tick % 5) -eq 0) {
        Write-WatchLog "tick $tick/$MaxTicks | kernel=$statusText | hf_missing=$($hfCheck.missing -join ',')"
    }
    Start-Sleep -Seconds $PollIntervalSec
}

if (-not $Ready) {
    if ($AuthDatasetId -and -not $AuthDeleted) {
        Remove-TempKaggleDataset -DatasetId $AuthDatasetId
    }
    Write-WatchLog "TIMEOUT: HF repo '$HfRepo' did not contain required files within $MaxHours hour(s)."
    exit 3
}

# Check free disk space on D: (>= 13 GB required before downloading)
$driveLetter = (Split-Path -Qualifier $WorkDir).TrimEnd(':')
$psDrive = Get-PSDrive -Name $driveLetter -ErrorAction SilentlyContinue
if ($psDrive) {
    $freeGb = [math]::Round($psDrive.Free / 1GB, 2)
    Write-WatchLog "Disk check ${driveLetter}: free=${freeGb} GB (required >= 13 GB)"
    if ($freeGb -lt 13.0) {
        Write-WatchLog "ABORT: Not enough free disk space on ${driveLetter}: ($freeGb GB < 13 GB)."
        exit 4
    }
}

$hfToken = Get-HfToken
$authArgs = @()
if ($hfToken) { $authArgs = @("-H", "Authorization: Bearer $hfToken") }

$targets = @("gguf_sha256.txt", "Modelfile", "eval_report.json", $GgufName)
foreach ($fname in $targets) {
    $url = "https://huggingface.co/$HfRepo/resolve/main/$fname"
    $dest = Join-Path $WorkDir $fname
    Write-WatchLog "Downloading $fname ..."
    if ($fname -eq "eval_report.json") {
        & curl.exe -sfL -o $dest @authArgs $url
        if ($LASTEXITCODE -ne 0) { Write-WatchLog "INFO: Optional eval_report.json not downloaded (exit=$LASTEXITCODE)." }
    } else {
        & curl.exe -fL -C - --retry 5 --retry-delay 5 -o $dest @authArgs $url
        if ($LASTEXITCODE -ne 0) {
            Write-WatchLog "ERROR: Download failed for $fname (curl exit=$LASTEXITCODE)."
            exit 5
        }
    }
}

# Verify SHA-256 against gguf_sha256.txt
$ggufPath = Join-Path $WorkDir $GgufName
$shaTxt = Get-Content (Join-Path $WorkDir "gguf_sha256.txt") -Raw
$expectedHash = ""
foreach ($line in ($shaTxt -split "`r?`n")) {
    if ($line -match '([0-9a-fA-F]{64})') {
        $candidate = $Matches[1].ToLowerInvariant()
        if ($line -match [regex]::Escape($GgufName) -or -not $expectedHash) {
            $expectedHash = $candidate
            if ($line -match [regex]::Escape($GgufName)) { break }
        }
    }
}
$actualHash = (Get-FileHash -Path $ggufPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-WatchLog "SHA-256 check | expected=$expectedHash | actual=$actualHash"
if (-not $expectedHash -or $expectedHash -ne $actualHash) {
    Write-WatchLog "ERROR: SHA-256 mismatch! Keeping files for inspection; aborting ollama create."
    exit 6
}

# Ensure Modelfile references the local downloaded GGUF filename
$modelfilePath = Join-Path $WorkDir "Modelfile"
$mfBody = Get-Content $modelfilePath -Raw
$mfBody = $mfBody -replace '(?m)^FROM\s+.*$', "FROM $ggufPath"
Set-Content -Path $modelfilePath -Value $mfBody -Encoding Utf8

Write-WatchLog "Creating Ollama model '$OllamaModel'..."
$createOut = (ollama create $OllamaModel -f $modelfilePath 2>&1) -join "`n"
Write-WatchLog "ollama create output: $createOut"
if ($LASTEXITCODE -ne 0) {
    Write-WatchLog "ERROR: ollama create failed (exit=$LASTEXITCODE)."
    exit 7
}

$ollamaList = (ollama list 2>&1) -join "`n"
if ($ollamaList -notmatch [regex]::Escape($OllamaModel)) {
    Write-WatchLog "ERROR: '$OllamaModel' not found in 'ollama list'!"
    exit 8
}
Write-WatchLog "VERIFIED: '$OllamaModel' installed in Ollama (keeping existing gemma4:e4b-it-q4_K_M)."

# Immediately delete temporary .gguf to reclaim disk (keep eval_report.json and watch.log)
Remove-Item -Path $ggufPath -Force -ErrorAction SilentlyContinue
Write-WatchLog "Cleaned up temporary GGUF: $ggufPath"

# Run 3 smoke tests
$smokePrompts = @(
    "bạn có thể làm những gì",
    "tạo cho tôi 1 video steve cầm cúp kim cương đi mine ở hang có hồ lava",
    "video nằm ở đâu"
)
foreach ($sp in $smokePrompts) {
    Write-WatchLog "SMOKE PROMPT: $sp"
    $ans = ($sp | ollama run $OllamaModel 2>&1) -join " "
    $snippet = if ($ans.Length -gt 500) { $ans.Substring(0, 500) } else { $ans }
    Write-WatchLog "SMOKE ANSWER: $snippet"
}

Write-WatchLog "DONE: All steps completed successfully for '$OllamaModel'."
exit 0
