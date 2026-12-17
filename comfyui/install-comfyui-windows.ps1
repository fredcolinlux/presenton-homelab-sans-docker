#requires -Version 5.1
<#
  Installeur ComfyUI pour Windows 11 (GPU NVIDIA), pour servir d'images à Presenton.

  Usage (double-clic sur install-comfyui-windows.bat, ou PowerShell administrateur) :
    .\install-comfyui-windows.ps1
    .\install-comfyui-windows.ps1 -InstallDir C:\AI\ComfyUI -PresentonIP IP_PRESENTON -Port 8188
    .\install-comfyui-windows.ps1 -Update
    .\install-comfyui-windows.ps1 -Uninstall

  Paramètres :
    -InstallDir DIR     dossier d'installation (défaut : C:\AI\ComfyUI)
    -PresentonIP IP     IP du serveur Presenton autorisée par le pare-feu (sinon : sous-réseau local)
    -Port N             port de ComfyUI (défaut : 8188)
    -SkipModel          ne pas télécharger le modèle SDXL Turbo
    -SkipAutostart      ne pas créer la tâche planifiée de démarrage
    -Autostart MODE     startup (au démarrage de Windows) ou logon (à l'ouverture de session)
    -Update             met à jour ComfyUI, PyTorch et les dépendances
    -Uninstall          supprime la tâche planifiée et la règle de pare-feu, puis propose de supprimer le dossier
    -Yes                ne pose pas de question (réponses par défaut)
#>
[CmdletBinding()]
param(
  [string]$InstallDir = "C:\AI\ComfyUI",
  [string]$PresentonIP = "",
  [ValidateRange(1, 65535)][int]$Port = 8188,
  [switch]$SkipModel,
  [switch]$SkipAutostart,
  [ValidateSet("", "startup", "logon")][string]$Autostart = "",
  [switch]$Update,
  [switch]$Uninstall,
  [switch]$Yes
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$ComfyRepo   = "https://github.com/comfyanonymous/ComfyUI.git"
$TorchIndex  = "https://download.pytorch.org/whl/cu128"
$TorchPkgs   = @("torch==2.9.1", "torchvision==0.24.1", "torchaudio==2.9.1")
$ModelUrl    = "https://huggingface.co/stabilityai/sdxl-turbo/resolve/main/sd_xl_turbo_1.0_fp16.safetensors"
$ModelName   = "sd_xl_turbo_1.0_fp16.safetensors"
$ModelMinLen = 6000000000   # le fichier fait environ 6,9 Go
$TaskName    = "ComfyUI Presenton"
$LogFile     = Join-Path $env:TEMP "comfyui-presenton-install.log"

function Write-Step($msg)  { Write-Host ""; Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Ok($msg)    { Write-Host "  [OK] $msg" -ForegroundColor Green }
function Write-Warn2($msg) { Write-Host "  [!] $msg" -ForegroundColor Yellow }
function Write-Err2($msg)  { Write-Host "ERREUR : $msg" -ForegroundColor Red }

function Stop-Installer($msg) {
  Write-Err2 $msg
  Write-Host "Journal : $LogFile"
  if (-not $Yes) { Read-Host "Appuie sur Entrée pour fermer" | Out-Null }
  exit 1
}

function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Read-Default([string]$prompt, [string]$default) {
  if ($Yes) { return $default }
  $a = Read-Host "$prompt [$default]"
  if ([string]::IsNullOrWhiteSpace($a)) { return $default }
  return $a.Trim()
}

function Read-YesNo([string]$prompt, [bool]$default) {
  if ($Yes) { return $default }
  $d = "o"; if (-not $default) { $d = "n" }
  $a = Read-Host "$prompt (o/n) [$d]"
  if ([string]::IsNullOrWhiteSpace($a)) { return $default }
  return ($a.Trim() -match "^[oOyY]")
}

function Invoke-Native([string]$exe, [string[]]$arguments, [string]$what) {
  Add-Content -Path $LogFile -Value ("`n> " + $exe + " " + ($arguments -join " "))
  $old = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  & $exe @arguments 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $LogFile -Append | Out-Host
  $code = $LASTEXITCODE
  $ErrorActionPreference = $old
  if ($code -ne 0) { Stop-Installer "$what a échoué (code $code)." }
}

function Refresh-Path {
  $machine = [Environment]::GetEnvironmentVariable("Path", "Machine")
  $user = [Environment]::GetEnvironmentVariable("Path", "User")
  $extra = @("$env:USERPROFILE\.local\bin", "$env:LOCALAPPDATA\Microsoft\WinGet\Links", "$env:ProgramFiles\Git\cmd")
  $env:Path = (@($machine, $user) + $extra) -join ";"
}

function Test-Command([string]$name) {
  return [bool](Get-Command $name -ErrorAction SilentlyContinue)
}

function Install-WithWinget([string]$id, [string]$label) {
  if (-not (Test-Command "winget")) {
    Stop-Installer "$label est absent et winget n'est pas disponible. Installe $label à la main puis relance."
  }
  if (Read-YesNo "$label est absent. L'installer avec winget ?" $true) {
    Invoke-Native "winget" @("install", "--id", $id, "-e", "--accept-source-agreements", "--accept-package-agreements") "Installation de $label"
    Refresh-Path
  }
}

function Get-Uv {
  Refresh-Path
  if (Test-Command "uv") { return (Get-Command "uv").Source }
  foreach ($c in @("$env:USERPROFILE\.local\bin\uv.exe", "$env:LOCALAPPDATA\Microsoft\WinGet\Links\uv.exe")) {
    if (Test-Path $c) { return $c }
  }
  return $null
}

function Get-LanIPv4 {
  try {
    return @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
      Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" } |
      Sort-Object -Property InterfaceMetric)
  } catch { return @() }
}

function Get-LocalSubnet {
  $ip = Get-LanIPv4 | Select-Object -First 1
  if (-not $ip) { return "LocalSubnet" }
  $addr = [Net.IPAddress]::Parse($ip.IPAddress).GetAddressBytes()
  [Array]::Reverse($addr)
  $n = [BitConverter]::ToUInt32($addr, 0)
  $bits = [int]$ip.PrefixLength
  $mask = [uint32]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $bits))
  if ($bits -eq 0) { $mask = [uint32]0 }
  $net = [uint32]($n -band $mask)
  $b = [BitConverter]::GetBytes($net); [Array]::Reverse($b)
  return ("{0}/{1}" -f ([Net.IPAddress]::new($b).ToString()), $bits)
}

function Get-StateFile { return (Join-Path $InstallDir ".comfyui-presenton-install.json") }

function Save-State {
  @{ InstallDir = $InstallDir; Port = $Port; PresentonIP = $PresentonIP } | ConvertTo-Json | Set-Content -Path (Get-StateFile) -Encoding UTF8
}

function Read-State {
  $f = Get-StateFile
  if (Test-Path $f) { try { return Get-Content $f -Raw | ConvertFrom-Json } catch {} }
  return $null
}

function Remove-FirewallRules {
  Get-NetFirewallRule -DisplayName "ComfyUI Presenton TCP *" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
}

function Stop-ComfyUI {
  $dir = $InstallDir.TrimEnd("\")
  Get-CimInstance Win32_Process -Filter "Name = 'python.exe'" -ErrorAction SilentlyContinue |
    Where-Object { (($_.ExecutablePath -and $_.ExecutablePath -like "$dir\*") -or ($_.CommandLine -and $_.CommandLine -like "*$dir*")) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

# ------------------------------------------------------------------ élévation
if (-not (Test-Admin)) {
  Write-Host "Droits administrateur nécessaires (pare-feu, tâche planifiée). Demande d'élévation..."
  $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"")
  foreach ($kv in $PSBoundParameters.GetEnumerator()) {
    if ($kv.Value -is [switch]) { if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" } }
    else { $argList += "-$($kv.Key)"; $argList += "`"$($kv.Value)`"" }
  }
  try { Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList $argList | Out-Null }
  catch { Write-Err2 "Élévation refusée. Relance en tant qu'administrateur." }
  exit
}

Write-Host "===================================================" -ForegroundColor Cyan
Write-Host " Installeur ComfyUI pour Presenton (Windows 11)" -ForegroundColor Cyan
Write-Host "===================================================" -ForegroundColor Cyan

# ------------------------------------------------------------------ désinstallation
if ($Uninstall) {
  Write-Step "Désinstallation"
  $state = Read-State
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
  Write-Ok "Tâche planifiée supprimée (si elle existait)."
  Remove-FirewallRules
  Write-Ok "Règle(s) de pare-feu supprimée(s) (si elles existaient)."
  Stop-ComfyUI
  if (Test-Path $InstallDir) {
    if (Read-YesNo "Supprimer aussi le dossier $InstallDir (ComfyUI, modèles, images) ?" $false) {
      Remove-Item -Path $InstallDir -Recurse -Force
      Write-Ok "Dossier supprimé : $InstallDir"
    } else {
      Write-Host "  Dossier conservé : $InstallDir"
    }
  }
  Write-Host ""
  Write-Host "Désinstallation terminée. uv, Git et Python 3.12 (géré par uv) sont laissés en place."
  if (-not $Yes) { Read-Host "Appuie sur Entrée pour fermer" | Out-Null }
  exit 0
}

# ------------------------------------------------------------------ questions
$state = Read-State
if ($state) {
  if (-not $PSBoundParameters.ContainsKey("Port") -and $state.Port) { $Port = [int]$state.Port }
  if (-not $PSBoundParameters.ContainsKey("PresentonIP") -and $state.PresentonIP) { $PresentonIP = [string]$state.PresentonIP }
}
if (-not $Update) {
  if (-not $PSBoundParameters.ContainsKey("InstallDir")) { $InstallDir = Read-Default "Dossier d'installation" $InstallDir }
  if (-not $PSBoundParameters.ContainsKey("Port")) { $Port = [int](Read-Default "Port de ComfyUI" "$Port") }
  if (-not $PSBoundParameters.ContainsKey("PresentonIP")) {
    $shown = "réseau local"; if ($PresentonIP) { $shown = $PresentonIP }
    $p = Read-Default "IP du serveur Presenton (vide = tout le réseau local)" $shown
    if ($p -eq "réseau local") { $PresentonIP = "" } else { $PresentonIP = $p }
  }
}
if ($PresentonIP -and -not ($PresentonIP -match "^\d{1,3}(\.\d{1,3}){3}$")) {
  Stop-Installer "IP du serveur Presenton invalide : $PresentonIP"
}
$InstallDir = [IO.Path]::GetFullPath($InstallDir).TrimEnd("\")

# ------------------------------------------------------------------ GPU
Write-Step "Carte graphique NVIDIA"
$smi = $null
foreach ($c in @("nvidia-smi.exe", "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe", "$env:SystemRoot\System32\nvidia-smi.exe")) {
  if (Test-Command $c) { $smi = (Get-Command $c).Source; break }
  if (Test-Path $c) { $smi = $c; break }
}
if ($smi) {
  $gpu = & $smi --query-gpu=name,memory.total,driver_version --format=csv,noheader 2>$null
  if ($gpu) { $gpu | ForEach-Object { Write-Ok "GPU détecté : $_" } } else { Write-Warn2 "nvidia-smi ne répond pas. Pilote NVIDIA installé ?" }
} else {
  Write-Warn2 "nvidia-smi introuvable : installe un pilote NVIDIA récent (série 580 ou plus pour une RTX 50)."
}

# ------------------------------------------------------------------ git et uv
Write-Step "Outils : Git et uv"
Refresh-Path
if (-not (Test-Command "git")) { Install-WithWinget "Git.Git" "Git" }
if (-not (Test-Command "git")) { Stop-Installer "Git est introuvable." }
Write-Ok ("Git : " + ((& git --version) -join ""))

$uv = Get-Uv
if (-not $uv) {
  Write-Host "  Installation de uv (gestionnaire Python d'Astral)..."
  try {
    $script = Invoke-RestMethod https://astral.sh/uv/install.ps1
    Invoke-Expression $script
  } catch {
    Write-Warn2 "Le script d'installation de uv a échoué, essai avec winget."
    Install-WithWinget "astral-sh.uv" "uv"
  }
  $uv = Get-Uv
}
if (-not $uv) { Stop-Installer "uv est introuvable après installation." }
Write-Ok ("uv : " + ((& $uv --version) -join ""))

Write-Step "Python 3.12 dédié (indépendant du Python de Windows, même si c'est 3.14)"
Invoke-Native $uv @("python", "install", "3.12") "Installation de Python 3.12"

# ------------------------------------------------------------------ ComfyUI
Write-Step "ComfyUI"
$mainPy = Join-Path $InstallDir "main.py"
if (Test-Path (Join-Path $InstallDir ".git")) {
  if ($Update -or (Read-YesNo "ComfyUI est déjà présent dans $InstallDir. Le mettre à jour ?" $true)) {
    Invoke-Native "git" @("-C", $InstallDir, "pull", "--ff-only") "Mise à jour de ComfyUI"
  }
} elseif ((Test-Path $mainPy)) {
  Write-Warn2 "Dossier ComfyUI sans git : mise à jour du code impossible, le reste continue."
} else {
  if ($Update) { Stop-Installer "ComfyUI n'est pas installé dans $InstallDir. Lance d'abord l'installation." }
  $parent = Split-Path -Parent $InstallDir
  if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  Invoke-Native "git" @("clone", $ComfyRepo, $InstallDir) "Téléchargement de ComfyUI"
}
if (-not (Test-Path $mainPy)) { Stop-Installer "main.py introuvable dans $InstallDir." }

$venv = Join-Path $InstallDir ".venv"
$vpy = Join-Path $venv "Scripts\python.exe"
if (-not (Test-Path $vpy)) {
  Invoke-Native $uv @("venv", "--python", "3.12", $venv) "Création de l'environnement Python"
}
Write-Ok ("Environnement : " + ((& $vpy --version) -join ""))

# ------------------------------------------------------------------ PyTorch
Write-Step "PyTorch CUDA 12.8 (compatible RTX 30xx et RTX 50xx)"
Invoke-Native $uv (@("pip", "install", "--python", $vpy) + $TorchPkgs + @("--index-url", $TorchIndex)) "Installation de PyTorch"

Write-Step "Dépendances de ComfyUI"
Invoke-Native $uv @("pip", "install", "--python", $vpy, "-r", (Join-Path $InstallDir "requirements.txt")) "Installation des dépendances"
# Les dépendances peuvent remplacer PyTorch : on remet la version CUDA 12.8.
Invoke-Native $uv (@("pip", "install", "--python", $vpy) + $TorchPkgs + @("--index-url", $TorchIndex)) "Vérification de PyTorch"

$check = & $vpy -c "import torch; print(torch.__version__, torch.version.cuda, torch.cuda.is_available(), (torch.cuda.get_device_name(0) if torch.cuda.is_available() else '-'), ' '.join(torch.cuda.get_arch_list()))" 2>&1
Write-Host "  PyTorch : $check"
if ("$check" -notmatch "sm_120") { Write-Warn2 "PyTorch n'annonce pas sm_120 (RTX 50xx). Vérifie le pilote NVIDIA." }
if ("$check" -notmatch "sm_86") { Write-Warn2 "PyTorch n'annonce pas sm_86 (RTX 30xx)." }
if ("$check" -notmatch "True") { Write-Warn2 "PyTorch ne voit pas de GPU CUDA. Vérifie le pilote NVIDIA." }

# ------------------------------------------------------------------ modèle
$modelDir = Join-Path $InstallDir "models\checkpoints"
$modelPath = Join-Path $modelDir $ModelName
if ($SkipModel) {
  Write-Warn2 "Téléchargement du modèle ignoré (-SkipModel)."
} else {
  Write-Step "Modèle SDXL Turbo ($ModelName, environ 6,9 Go)"
  New-Item -ItemType Directory -Force -Path $modelDir | Out-Null
  if ((Test-Path $modelPath) -and ((Get-Item $modelPath).Length -ge $ModelMinLen)) {
    Write-Ok "Modèle déjà présent."
  } else {
    $part = "$modelPath.part"
    Write-Host "  Téléchargement en cours (reprise possible s'il est interrompu)..."
    & curl.exe -L --fail --retry 5 --retry-delay 5 -C - -o $part $ModelUrl
    if ($LASTEXITCODE -ne 0) { Stop-Installer "Téléchargement du modèle échoué. Relance l'installeur pour reprendre." }
    if ((Get-Item $part).Length -lt $ModelMinLen) { Stop-Installer "Fichier modèle incomplet ($((Get-Item $part).Length) octets)." }
    Move-Item -Force $part $modelPath
    Write-Ok "Modèle téléchargé."
  }
}

# ------------------------------------------------------------------ lancement
Write-Step "Script de lancement"
$runBat = Join-Path $InstallDir "run-comfyui-lan.bat"
$runLines = @(
  "@echo off",
  "REM Genere par install-comfyui-windows.ps1",
  "REM Lance ComfyUI sur le reseau local, port $Port.",
  "cd /d `"%~dp0`"",
  "if not exist `".venv\Scripts\python.exe`" (",
  "  echo .venv\Scripts\python.exe introuvable. Relance install-comfyui-windows.ps1",
  "  exit /b 1",
  ")",
  "`".venv\Scripts\python.exe`" main.py --listen 0.0.0.0 --port $Port"
)
Set-Content -Path $runBat -Value $runLines -Encoding ASCII
$dbgBat = Join-Path $InstallDir "run-comfyui-lan-debug.bat"
Set-Content -Path $dbgBat -Encoding ASCII -Value @(
  "@echo off",
  "cd /d `"%~dp0`"",
  "call `"%~dp0run-comfyui-lan.bat`"",
  "echo.",
  "echo ComfyUI s'est arrete. Cette fenetre reste ouverte pour lire les erreurs.",
  "pause"
)
Write-Ok "Créé : $runBat"

# ------------------------------------------------------------------ pare-feu
Write-Step "Pare-feu Windows"
$ruleName = "ComfyUI Presenton TCP $Port"
Remove-FirewallRules
if ($PresentonIP) {
  New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress $PresentonIP -Profile Any | Out-Null
  Write-Ok "Port TCP $Port autorisé uniquement depuis le serveur Presenton ($PresentonIP)."
} else {
  $remote = Get-LocalSubnet
  New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress $remote -Profile Any | Out-Null
  Write-Warn2 "Aucune IP Presenton donnée : port TCP $Port autorisé depuis tout le sous-réseau local ($remote)."
  Write-Warn2 "Pour limiter au seul serveur Presenton : relance avec -PresentonIP IP_PRESENTON. N'ouvre jamais ce port sur Internet."
}

# ------------------------------------------------------------------ démarrage auto
if (-not $SkipAutostart) {
  $mode = $Autostart
  if (-not $mode) {
    if ($Update -and (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) { $mode = "keep" }
    elseif (Read-YesNo "Démarrer ComfyUI automatiquement avec Windows ?" $true) {
      $choice = Read-Default "Au démarrage de Windows (startup) ou à l'ouverture de session (logon)" "startup"
      if ($choice -eq "logon") { $mode = "logon" } else { $mode = "startup" }
    } else { $mode = "none" }
  }
  if ($mode -eq "startup" -or $mode -eq "logon") {
    Write-Step "Démarrage automatique ($mode)"
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    $action = New-ScheduledTaskAction -Execute $runBat -WorkingDirectory $InstallDir
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
    if ($mode -eq "startup") {
      $trigger = New-ScheduledTaskTrigger -AtStartup
      $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    } else {
      $me = "$env:USERDOMAIN\$env:USERNAME"
      $trigger = New-ScheduledTaskTrigger -AtLogOn -User $me
      $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
    }
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal | Out-Null
    Write-Ok "Tâche planifiée créée : $TaskName"
  }
} else {
  Write-Warn2 "Tâche planifiée ignorée (-SkipAutostart)."
}

Save-State

# ------------------------------------------------------------------ test
Write-Step "Démarrage et test de ComfyUI"
Stop-ComfyUI
Start-Sleep -Seconds 2
Start-Process -FilePath $runBat -WorkingDirectory $InstallDir -WindowStyle Minimized
$ok = $false
for ($i = 0; $i -lt 60; $i++) {
  Start-Sleep -Seconds 3
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/system_stats" -TimeoutSec 5
    if ($resp.StatusCode -eq 200) { $ok = $true; break }
  } catch {}
}
if ($ok) { Write-Ok "ComfyUI répond sur http://127.0.0.1:$Port/system_stats" }
else { Write-Warn2 "ComfyUI ne répond pas encore. Regarde la fenêtre ComfyUI pour lire l'erreur, ou lance run-comfyui-lan-debug.bat." }

Write-Host ""
Write-Host "===================================================" -ForegroundColor Green
Write-Host " Terminé." -ForegroundColor Green
Write-Host " Adresse(s) IPv4 de ce PC (à donner à l'installeur Presenton) :"
Get-LanIPv4 | ForEach-Object { Write-Host ("   {0}  (port {1}, carte : {2})" -f $_.IPAddress, $Port, $_.InterfaceAlias) -ForegroundColor Green }
Write-Host " Côté serveur Presenton, en root : ./install.sh configure --comfy-primary IP_DE_CE_PC"
Write-Host "===================================================" -ForegroundColor Green
if (-not $Yes) { Read-Host "Appuie sur Entrée pour fermer" | Out-Null }
