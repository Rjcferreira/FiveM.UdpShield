@echo off
setlocal EnableExtensions
title FiveM UDP Shield - Recolher Diagnostico
color 0B

fltmc >nul 2>&1
if errorlevel 1 (
  echo A solicitar permissoes de Administrador...
  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

echo ========================================================
echo   FiveM UDP Shield - Recolha de Diagnostico
echo ========================================================
echo Este processo e apenas de leitura e nao envia dados.
echo.

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$raw=Get-Content -LiteralPath '%~f0' -Raw; $marker='# POWERSHELL-SHIELD-DIAGNOSTIC'; $at=$raw.LastIndexOf($marker); if($at -lt 0){throw 'Bloco de diagnostico nao encontrado.'}; Invoke-Expression $raw.Substring($at+$marker.Length)"
set "RESULT=%ERRORLEVEL%"
echo.
if "%RESULT%"=="0" echo Diagnostico concluido.
if not "%RESULT%"=="0" echo O diagnostico terminou com erro.
echo.
pause
exit /b %RESULT%

# POWERSHELL-SHIELD-DIAGNOSTIC
$ErrorActionPreference = 'Continue'
$install = 'C:\ProgramData\FiveMUdpShield'
$logDirectory = Join-Path $install 'logs'
New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
$report = Join-Path $logDirectory ("diagnostic-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
Start-Transcript -LiteralPath $report -Force | Out-Null

function Section([string]$Title) {
    Write-Host ''
    Write-Host ('=' * 72)
    Write-Host $Title
    Write-Host ('=' * 72)
}

try {
    Section 'SISTEMA'
    Write-Host "Data:         $(Get-Date -Format o)"
    Write-Host "Maquina:      $env:COMPUTERNAME"
    Write-Host "Windows:      $((Get-CimInstance Win32_OperatingSystem).Caption)"
    Write-Host "Build:        $((Get-CimInstance Win32_OperatingSystem).BuildNumber)"
    Write-Host "PowerShell:   $($PSVersionTable.PSVersion)"
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    Write-Host "Administrador: $($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))"

    Section 'INTERFACES IPV4 ATIVAS'
    Get-NetIPConfiguration | Where-Object IPv4Address | Select-Object InterfaceAlias, InterfaceDescription, @{N='IPv4';E={$_.IPv4Address.IPAddress}}, @{N='Gateway';E={$_.IPv4DefaultGateway.NextHop}} | Format-Table -AutoSize

    Section 'CONFIGURACAO DO SHIELD'
    $configPath = Join-Path $install 'config.json'
    $ports = @(30120, 30121, 8080, 8081, 3306)
    if (Test-Path -LiteralPath $configPath) {
        $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
        $config | Select-Object PublicBindAddress, PublicPort, GameAddress, GamePort, PanelBindAddress, PanelPort, ProtectionEnabled, ConfigurationConfirmed, ConfiguredForMachine | Format-List
        $ports += @($config.PublicPort, $config.GamePort, $config.PanelPort)
    } else { Write-Host 'config.json nao encontrado.' }
    $ports = @($ports | Where-Object { $_ -as [int] } | ForEach-Object { [int]$_ } | Sort-Object -Unique)

    Section 'PROCESSOS RELEVANTES'
    Get-CimInstance Win32_Process | Where-Object { $_.Name -match '(?i)(FiveM\.UdpShield|FiveMUdpShield|UdpShield|FXServer|MariaDB|MySQL)' } | Select-Object ProcessId, ParentProcessId, Name, ExecutablePath, CreationDate | Format-Table -AutoSize

    Section 'SERVICOS RELEVANTES'
    Get-CimInstance Win32_Service | Where-Object { ($_.Name + ' ' + $_.DisplayName + ' ' + $_.PathName) -match '(?i)(FiveM.*Shield|UdpShield|MariaDB|MySQL)' } | Select-Object Name, DisplayName, State, StartMode, PathName | Format-List

    Section 'TAREFAS AGENDADAS DO SHIELD'
    Get-ScheduledTask | Where-Object { ($_.TaskName + ' ' + $_.TaskPath + ' ' + (($_.Actions.Execute) -join ' ')) -match '(?i)(FiveM.*Shield|UdpShield)' } | Select-Object TaskPath, TaskName, State, Actions | Format-List

    Section 'LISTENERS TCP E UDP'
    $listeners = @()
    $listeners += Get-NetUDPEndpoint -ErrorAction SilentlyContinue | Where-Object LocalPort -in $ports | ForEach-Object { [pscustomobject]@{Protocol='UDP';Address=$_.LocalAddress;Port=$_.LocalPort;Pid=$_.OwningProcess} }
    $listeners += Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object LocalPort -in $ports | ForEach-Object { [pscustomobject]@{Protocol='TCP';Address=$_.LocalAddress;Port=$_.LocalPort;Pid=$_.OwningProcess} }
    $listeners | Sort-Object Port, Protocol | ForEach-Object { $owner=Get-Process -Id $_.Pid -ErrorAction SilentlyContinue; [pscustomobject]@{Protocol=$_.Protocol;Address=$_.Address;Port=$_.Port;Pid=$_.Pid;Process=$owner.ProcessName} } | Format-Table -AutoSize
    if (-not $listeners) { Write-Host 'Nenhum listener encontrado nas portas verificadas.' }

    Section 'FIREWALL DO SHIELD'
    Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object DisplayName -match '(?i)FiveM.*Shield' | Select-Object DisplayName, Enabled, Direction, Action, Profile | Format-Table -AutoSize

    Section 'ESTADO DA BASE DE DADOS'
    $databaseServices = @(Get-CimInstance Win32_Service | Where-Object { ($_.Name + ' ' + $_.DisplayName) -match '(?i)(MariaDB|MySQL)' })
    if ($databaseServices) { $databaseServices | Select-Object Name, DisplayName, State, StartMode | Format-Table -AutoSize } else { Write-Host 'Nenhum servico MySQL/MariaDB foi encontrado.' }
    $databaseListeners = @(Get-NetTCPConnection -State Listen -LocalPort 3306 -ErrorAction SilentlyContinue)
    if ($databaseListeners) { Write-Host 'Existe listener TCP na porta 3306.' } else { Write-Host 'AVISO: nao existe listener TCP na porta 3306.' }

    Section 'STARTUP E LOGS RECENTES DO SHIELD'
    foreach ($fileName in @('startup-status.log','startup-error.log')) {
        $file = Join-Path $install $fileName
        if (Test-Path -LiteralPath $file) { Write-Host "--- $fileName ---"; Get-Content -LiteralPath $file -Tail 100 }
    }
    $latestRuntime = Get-ChildItem -LiteralPath $logDirectory -Filter 'shield-*.log' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if ($latestRuntime) { Write-Host "--- $($latestRuntime.Name) ---"; Get-Content -LiteralPath $latestRuntime.FullName -Tail 500 }

    Section 'RESULTADO'
    Write-Host "Relatorio guardado em: $report"
} finally {
    Stop-Transcript | Out-Null
}

Write-Host ''
Write-Host "RELATORIO: $report" -ForegroundColor Green
exit 0
