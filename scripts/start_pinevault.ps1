<#
[DEPRECATED] PinePlay PC no longer requires a PC-hosted vault tunnel or cloudflared.
Account sync and Google auth now run directly against Cloudflare D1 via bridge/worker.js.
Kept solely for backward compatibility with older documentation/tests.
#>
[CmdletBinding()]
param(
    [int]$Port = 8090,
    [string]$BridgeUrl = "",
    [string]$AdminToken = "",
    [int]$WaitTimeoutSeconds = 45
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Write-Warning "[DEPRECATED] Luong PC Server / cloudflared da ngung su dung. PinePlay PC hien dong bo truc tiep qua Google & Cloudflare D1."

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
} catch {
}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ScriptDir = $PSScriptRoot
$RepoRoot = Split-Path -Parent $ScriptDir
$LocalConfigPath = Join-Path $ScriptDir "pinevault.local.ps1"

if (Test-Path -LiteralPath $LocalConfigPath) {
    Write-Host "Dang nap cau hinh cuc bo tu scripts/pinevault.local.ps1..." -ForegroundColor DarkGray
    . $LocalConfigPath
}

if ([string]::IsNullOrWhiteSpace($BridgeUrl)) {
    $BridgeUrl = [string]$env:PINEPLAY_BRIDGE_URL
}
if ([string]::IsNullOrWhiteSpace($AdminToken)) {
    $AdminToken = [string]$env:PINEPLAY_ADMIN_TOKEN
}

$BridgeUrl = $BridgeUrl.Trim()
$AdminToken = $AdminToken.Trim()

function Resolve-BridgeConfigEndpoint {
    param([string]$RawUrl)
    if ([string]::IsNullOrWhiteSpace($RawUrl)) {
        return $null
    }
    $parsed = $null
    if (-not [System.Uri]::TryCreate($RawUrl, [System.UriKind]::Absolute, [ref]$parsed)) {
        return $null
    }
    if ($parsed.Scheme -ne "https" -or [string]::IsNullOrWhiteSpace($parsed.Host)) {
        return $null
    }
    $builder = New-Object System.UriBuilder($parsed)
    $cleanPath = $builder.Path.TrimEnd("/")
    if ([string]::IsNullOrWhiteSpace($cleanPath)) {
        $builder.Path = "/config"
    } else {
        $builder.Path = $cleanPath
    }
    $builder.Query = ""
    $builder.Fragment = ""
    return $builder.Uri.AbsoluteUri
}

function Read-SharedFileText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return ""
    }
    $fs = $null
    $sr = $null
    try {
        $fs = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite
        )
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
        return $sr.ReadToEnd()
    } catch {
        return ""
    } finally {
        if ($null -ne $sr) { $sr.Dispose() }
        if ($null -ne $fs) { $fs.Dispose() }
    }
}

function Stop-ChildProcessSafe {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Label
    )
    if ($null -eq $Process) {
        return
    }
    try {
        $Process.Refresh()
        if (-not $Process.HasExited) {
            Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
            [void]$Process.WaitForExit(3000)
            Write-Host "Da dung $Label (PID $($Process.Id))." -ForegroundColor DarkGray
        }
    } catch {
    }
}

function Get-HttpErrorDetail {
    param($ErrorRecord)
    $statusCode = $null
    $bodyText = ""
    $exc = $ErrorRecord.Exception

    if ($ErrorRecord.ErrorDetails -and -not [string]::IsNullOrWhiteSpace($ErrorRecord.ErrorDetails.Message)) {
        $bodyText = $ErrorRecord.ErrorDetails.Message.Trim()
    }

    if ($null -ne $exc -and ($exc.PSObject.Properties.Name -contains "Response") -and $null -ne $exc.Response) {
        $resp = $exc.Response
        try {
            if ($resp.PSObject.Properties.Name -contains "StatusCode") {
                $statusCode = [int]$resp.StatusCode
            }
            if ([string]::IsNullOrWhiteSpace($bodyText) -and ($resp.PSObject.Methods.Name -contains "GetResponseStream")) {
                $stream = $resp.GetResponseStream()
                if ($null -ne $stream) {
                    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
                    $bodyText = $reader.ReadToEnd().Trim()
                    $reader.Dispose()
                }
            }
        } catch {
        }
    }

    return @{
        StatusCode = $statusCode
        Body       = $bodyText
        Message    = if ($null -ne $exc) { $exc.Message } else { [string]$ErrorRecord }
    }
}

$NormalizedBridgeUrl = Resolve-BridgeConfigEndpoint -RawUrl $BridgeUrl
if ([string]::IsNullOrWhiteSpace($NormalizedBridgeUrl) -or [string]::IsNullOrWhiteSpace($AdminToken)) {
    Write-Host "Thieu cau hinh PinePlay Bridge URL (https://...) hoac ADMIN_TOKEN." -ForegroundColor Red
    Write-Host ""
    Write-Host "Hay thiet lap bien moi truong truoc khi chay:" -ForegroundColor Yellow
    Write-Host '  $env:PINEPLAY_BRIDGE_URL = "https://pineplay-bridge.<subdomain>.workers.dev/config"'
    Write-Host '  $env:PINEPLAY_ADMIN_TOKEN = "<ADMIN_TOKEN_CUA_BAN>"'
    Write-Host ""
    Write-Host "Hoac tao file scripts/pinevault.local.ps1 (da duoc .gitignore bo qua) voi noi dung tuong tu." -ForegroundColor Yellow
    exit 1
}

$PythonCmd = Get-Command python -ErrorAction SilentlyContinue
if ($null -eq $PythonCmd) {
    Write-Host "Khong tim thay Python trong PATH. Hay cai Python 3 va mo lai terminal." -ForegroundColor Red
    exit 1
}

$CloudflaredCmd = Get-Command cloudflared -ErrorAction SilentlyContinue
if ($null -eq $CloudflaredCmd) {
    Write-Host "Khong tim thay cloudflared. Hay cai bang lenh:" -ForegroundColor Red
    Write-Host "  winget install --id Cloudflare.cloudflared" -ForegroundColor Yellow
    Write-Host "Sau khi cai xong, dong va mo lai cua so PowerShell/CMD roi chay lai script nay." -ForegroundColor Yellow
    exit 1
}

$ServerScript = Join-Path $ScriptDir "vault_dev_server.py"
if (-not (Test-Path -LiteralPath $ServerScript)) {
    Write-Host "Khong tim thay $ServerScript" -ForegroundColor Red
    exit 1
}

$LogDir = Join-Path $env:TEMP "pinevault_tunnel"
if (-not (Test-Path -LiteralPath $LogDir)) {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
}

$VaultStdoutLog = Join-Path $LogDir "vault.stdout.log"
$VaultStderrLog = Join-Path $LogDir "vault.stderr.log"
$TunnelStdoutLog = Join-Path $LogDir "cloudflared.stdout.log"
$TunnelStderrLog = Join-Path $LogDir "cloudflared.stderr.log"

foreach ($logPath in @($VaultStdoutLog, $VaultStderrLog, $TunnelStdoutLog, $TunnelStderrLog)) {
    if (Test-Path -LiteralPath $logPath) {
        Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue
    }
}

$PythonProc = $null
$TunnelProc = $null

try {
    Write-Host "[1/3] Dang khoi chay may chu PineVault cuc bo tai http://127.0.0.1:$Port ..." -ForegroundColor Cyan
    $PythonProc = Start-Process -FilePath $PythonCmd.Source `
        -ArgumentList @("-u", $ServerScript, "--host", "127.0.0.1", "--port", "$Port") `
        -WorkingDirectory $RepoRoot `
        -WindowStyle Hidden `
        -RedirectStandardOutput $VaultStdoutLog `
        -RedirectStandardError $VaultStderrLog `
        -PassThru

    $healthReady = $false
    $healthDeadline = (Get-Date).AddSeconds(12)
    while ((Get-Date) -lt $healthDeadline) {
        if ($PythonProc.HasExited) {
            Write-Host "May chu PineVault da dung bat ngo (exit $($PythonProc.ExitCode))." -ForegroundColor Red
            $errText = Read-SharedFileText -Path $VaultStderrLog
            if (-not [string]::IsNullOrWhiteSpace($errText)) {
                Write-Host $errText -ForegroundColor DarkRed
            }
            exit 1
        }
        try {
            $health = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/api/health" -Method Get -TimeoutSec 2 -UseBasicParsing
            if ($null -ne $health -and $health.ok) {
                $healthReady = $true
                break
            }
        } catch {
        }
        Start-Sleep -Milliseconds 350
    }

    if (-not $healthReady) {
        Write-Host "Timeout cho may chu PineVault san sang tren cong $Port." -ForegroundColor Red
        $errText = Read-SharedFileText -Path $VaultStderrLog
        if (-not [string]::IsNullOrWhiteSpace($errText)) {
            Write-Host $errText -ForegroundColor DarkRed
        }
        exit 1
    }

    Write-Host "[2/3] Dang mo Cloudflare Quick Tunnel toi http://127.0.0.1:$Port ..." -ForegroundColor Cyan
    $TunnelProc = Start-Process -FilePath $CloudflaredCmd.Source `
        -ArgumentList @("tunnel", "--no-autoupdate", "--url", "http://127.0.0.1:$Port") `
        -WorkingDirectory $RepoRoot `
        -WindowStyle Hidden `
        -RedirectStandardOutput $TunnelStdoutLog `
        -RedirectStandardError $TunnelStderrLog `
        -PassThru

    $TunnelRegex = [regex]::new('https://(?!api\.)[a-z0-9-]+\.trycloudflare\.com', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $TunnelUrl = $null
    $tunnelDeadline = (Get-Date).AddSeconds([Math]::Max(15, $WaitTimeoutSeconds))

    while ((Get-Date) -lt $tunnelDeadline) {
        $combinedLogs = (Read-SharedFileText -Path $TunnelStderrLog) + "`n" + (Read-SharedFileText -Path $TunnelStdoutLog)
        $m = $TunnelRegex.Match($combinedLogs)
        if ($m.Success) {
            $TunnelUrl = $m.Value.TrimEnd("/").ToLowerInvariant()
            break
        }
        if ($TunnelProc.HasExited) {
            Write-Host "cloudflared da thoat som (exit $($TunnelProc.ExitCode))." -ForegroundColor Red
            Write-Host $combinedLogs -ForegroundColor DarkRed
            exit 1
        }
        Start-Sleep -Milliseconds 500
    }

    if ([string]::IsNullOrWhiteSpace($TunnelUrl)) {
        Write-Host "Khong lay duoc link trycloudflare.com trong ${WaitTimeoutSeconds}s." -ForegroundColor Red
        Write-Host "Xem log tai: $TunnelStderrLog" -ForegroundColor Yellow
        $combinedLogs = (Read-SharedFileText -Path $TunnelStderrLog) + "`n" + (Read-SharedFileText -Path $TunnelStdoutLog)
        if (-not [string]::IsNullOrWhiteSpace($combinedLogs)) {
            Write-Host $combinedLogs -ForegroundColor DarkGray
        }
        exit 1
    }

    Write-Host "[3/3] Dang cap nhat Tunnel URL len Cloudflare Bridge..." -ForegroundColor Cyan
    $postBody = (@{ vault_url = $TunnelUrl } | ConvertTo-Json -Compress)
    $postHeaders = @{
        "Authorization" = "Bearer $AdminToken"
    }

    try {
        $bridgeResp = Invoke-RestMethod `
            -Uri $NormalizedBridgeUrl `
            -Method Post `
            -Headers $postHeaders `
            -Body $postBody `
            -ContentType "application/json; charset=utf-8" `
            -TimeoutSec 15 `
            -UseBasicParsing
    } catch {
        $detail = Get-HttpErrorDetail -ErrorRecord $_
        $codeLabel = if ($null -ne $detail.StatusCode) { "HTTP $($detail.StatusCode)" } else { "Loi ket noi" }
        Write-Host "Cap nhat Bridge that bai ($codeLabel): $($detail.Message)" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($detail.Body)) {
            Write-Host "Phan hoi may chu: $($detail.Body)" -ForegroundColor DarkRed
        }
        exit 1
    }

    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host " PineVault PC Tunnel dang hoat dong!" -ForegroundColor Green
    Write-Host " Local Server : http://127.0.0.1:$Port" -ForegroundColor Green
    Write-Host " Public Tunnel: $TunnelUrl" -ForegroundColor Green
    Write-Host " Bridge Config: $NormalizedBridgeUrl" -ForegroundColor Green
    if ($null -ne $bridgeResp -and ($bridgeResp.PSObject.Properties.Name -contains "updated_at") -and $bridgeResp.updated_at) {
        Write-Host " Updated At   : $($bridgeResp.updated_at)" -ForegroundColor Green
    }
    Write-Host " Thu muc log  : $LogDir" -ForegroundColor Green
    Write-Host " Nhan Ctrl+C hoac dong cua so nay de tat an toan." -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    while ($true) {
        Start-Sleep -Seconds 2
        if ($PythonProc.HasExited) {
            Write-Host "Canh bao: May chu PineVault cuc bo da dung (exit $($PythonProc.ExitCode))." -ForegroundColor Red
            break
        }
        if ($TunnelProc.HasExited) {
            Write-Host "Canh bao: cloudflared tunnel da dung (exit $($TunnelProc.ExitCode))." -ForegroundColor Red
            break
        }
    }
} finally {
    Write-Host ""
    Write-Host "Dang don dep tien trinh PineVault va cloudflared..." -ForegroundColor Yellow
    Stop-ChildProcessSafe -Process $TunnelProc -Label "cloudflared"
    Stop-ChildProcessSafe -Process $PythonProc -Label "PineVault Python server"
}
