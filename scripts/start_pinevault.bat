@echo off
REM [DEPRECATED] PinePlay PC now syncs directly with Cloud Google + Cloudflare D1.
chcp 65001 >nul
echo [DEPRECATED] Luong PC Server da ngung su dung. Hay mo ung dung PinePlay PC.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start_pinevault.ps1" %*
echo.
pause
