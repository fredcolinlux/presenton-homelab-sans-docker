@echo off
chcp 65001 >nul
REM Lanceur de l'installeur ComfyUI pour Presenton (Windows 11, GPU NVIDIA).
REM Double-clic : demande les droits administrateur puis lance le script PowerShell.
REM Les parametres sont transmis, par exemple : install-comfyui-windows.bat -Update
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Demande des droits administrateur...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-comfyui-windows.ps1" %*
echo.
pause
