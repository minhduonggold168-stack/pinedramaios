<#
.SYNOPSIS
  Upload a temporary private Kaggle dataset containing HF_TOKEN (outside git),
  push `training_pc/train_pc_kaggle.py` to Kaggle GPU, write non-secret config
  for `watch_and_install_model.ps1`, and check status once (max 60s wait).
#>
[CmdletBinding()]
param(
    [string]$KaggleKernelSlug = "pineplay-pc-gemma4-e4b-train",
    [string]$AuthDatasetSlug = "pineplay-pc-hf-auth-tmp",
    [string]$WatchDir = "D:\_tmp_pineplay_model",
    [string]$HfRepoName = "pineplay-pc-gemma4-e4b-gguf"
)

$ErrorActionPreference = "Stop"

$kaggleJson = Join-Path $env:USERPROFILE ".kaggle\kaggle.json"
if (-not (Test-Path $kaggleJson)) {
    throw "Missing $kaggleJson. Place your Kaggle API token JSON there first."
}
if (-not (Get-Command kaggle -ErrorAction SilentlyContinue)) {
    throw "kaggle CLI not found in PATH. Install with: pip install kaggle"
}

$hfToken = $env:HF_TOKEN
if (-not $hfToken) {
    $hfToken = [Environment]::GetEnvironmentVariable("HF_TOKEN", "User")
}
if (-not $hfToken) {
    throw "HF_TOKEN is not set in Process or User environment."
}

$kgCfg = Get-Content $kaggleJson -Raw | ConvertFrom-Json
$kgUser = $kgCfg.username
if (-not $kgUser) {
    throw "Could not read username from kaggle.json."
}

$hfMe = Invoke-RestMethod -Uri "https://huggingface.co/api/whoami-v2" -Headers @{ Authorization = "Bearer $hfToken" } -TimeoutSec 20
$hfUser = $hfMe.name
$hfRepoId = "$hfUser/$HfRepoName"
Write-Host "[OK] HF user: $hfUser -> repo: $hfRepoId"

# 1. Create temp private Kaggle dataset with hf_token.txt OUTSIDE git repo
$tmpAuthDir = Join-Path $env:TEMP ("pp_hf_auth_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
$stageDir = Join-Path $env:TEMP ("pp_kaggle_stage_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmpAuthDir, $stageDir | Out-Null

try {
    Set-Content -Path (Join-Path $tmpAuthDir "hf_token.txt") -Value $hfToken -NoNewline -Encoding Ascii
    $dsMeta = @{
        title = $AuthDatasetSlug
        id = "$kgUser/$AuthDatasetSlug"
        licenses = @(@{ name = "other" })
        isPrivate = $true
    } | ConvertTo-Json -Depth 4
    Set-Content -Path (Join-Path $tmpAuthDir "dataset-metadata.json") -Value $dsMeta -Encoding Ascii

    $authDatasetId = "$kgUser/$AuthDatasetSlug"
    try {
        kaggle datasets create -p $tmpAuthDir -u 2>&1 | Out-Host
    } catch {
        Write-Host "[INFO] Dataset create returned non-zero; attempting version update..."
        kaggle datasets version -p $tmpAuthDir -m "refresh tmp token" 2>&1 | Out-Host
    }
    Write-Host "[OK] Uploaded temporary private auth dataset: $authDatasetId"
} finally {
    # Immediately wipe local copy of hf_token.txt
    if (Test-Path $tmpAuthDir) {
        Remove-Item -Recurse -Force $tmpAuthDir -ErrorAction SilentlyContinue
    }
}

try {
    $here = $PSScriptRoot
    Copy-Item (Join-Path $here "train_pc_kaggle.py") (Join-Path $stageDir "train_pc_kaggle.py")
    Copy-Item (Join-Path $here "train_pineplay_pc.jsonl") (Join-Path $stageDir "train_pineplay_pc.jsonl")
    Copy-Item (Join-Path $here "build_dataset.py") (Join-Path $stageDir "build_dataset.py")

    $meta = Get-Content (Join-Path $here "kernel-metadata.json") -Raw | ConvertFrom-Json
    $meta.id = "$kgUser/$KaggleKernelSlug"
    $meta.title = $KaggleKernelSlug
    $meta.dataset_sources = @("$kgUser/$AuthDatasetSlug")
    Set-Content -Path (Join-Path $stageDir "kernel-metadata.json") -Value ($meta | ConvertTo-Json -Depth 4) -Encoding Utf8

    kaggle kernels push -p $stageDir 2>&1 | Out-Host
    $kernelId = "$kgUser/$KaggleKernelSlug"
    $kernelUrl = "https://www.kaggle.com/code/$kernelId"

    New-Item -ItemType Directory -Force -Path $WatchDir | Out-Null
    $watchCfg = @{
        hf_repo = $hfRepoId
        gguf_filename = "pineplay-pc-gemma4-e4b-q4_k_m.gguf"
        ollama_model = "pineplay-pc-v1"
        kaggle_kernel_id = $kernelId
        kaggle_kernel_url = $kernelUrl
        kaggle_auth_dataset_id = "$kgUser/$AuthDatasetSlug"
        work_dir = $WatchDir
    } | ConvertTo-Json -Depth 4
    Set-Content -Path (Join-Path $WatchDir "watch_config.json") -Value $watchCfg -Encoding Utf8

    Write-Host "[INFO] Waiting 45s before checking initial Kaggle kernel status..."
    Start-Sleep -Seconds 45
    $status = (kaggle kernels status $kernelId 2>&1) -join " "
    Write-Host "[STATUS] $kernelUrl -> $status"
} finally {
    if (Test-Path $stageDir) {
        Remove-Item -Recurse -Force $stageDir -ErrorAction SilentlyContinue
    }
}
