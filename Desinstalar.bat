@echo off
setlocal EnableExtensions
title Desinstalar FiveM UDP Shield

fltmc >nul 2>&1
if errorlevel 1 (
  echo [##------------------] 10%%  A pedir permissoes de Administrador...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

if defined SHIELD_BATCH_LOGGED goto logging_ready
set "SHIELD_BATCH_LOGGED=1"
set "SHIELD_BATCH_PATH=%~f0"
set "SHIELD_LOG_DIR=C:\ProgramData\FiveMUdpShield\logs"
if not exist "%SHIELD_LOG_DIR%" mkdir "%SHIELD_LOG_DIR%" >nul 2>&1
for /f "delims=" %%T in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "SHIELD_BATCH_LOG=%SHIELD_LOG_DIR%\shutdown-%%T.log"
powershell -NoProfile -ExecutionPolicy Bypass -Command "& $env:ComSpec /d /c ('\"' + $env:SHIELD_BATCH_PATH + '\"') 2>&1 | Tee-Object -FilePath $env:SHIELD_BATCH_LOG -Append; exit $LASTEXITCODE"
exit /b %errorlevel%
:logging_ready
echo Log desta desativacao: %SHIELD_BATCH_LOG%

echo ========================================================
echo       FiveM UDP Shield - Desativacao
echo ========================================================
echo [####----------------] 20%%  A encerrar a tarefa automatica...
schtasks /end /tn "FiveM UDP Shield" >nul 2>&1
schtasks /delete /tn "FiveM UDP Shield" /f >nul 2>&1

echo [########------------] 40%%  A remover servicos anteriores...
sc stop FiveMUdpShield >nul 2>&1
sc delete FiveMUdpShield >nul 2>&1
sc stop "FiveM UDP Shield" >nul 2>&1
sc delete "FiveM UDP Shield" >nul 2>&1

echo [############--------] 60%%  A terminar processos e libertar portas...
taskkill /im FiveM.UdpShield.exe /f >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-CimInstance Win32_Process | Where-Object Name -ieq 'FiveM.UdpShield.exe' | ForEach-Object { Invoke-CimMethod -InputObject $_ -MethodName Terminate | Out-Null }" >nul 2>&1

echo [################----] 80%%  A remover regras de firewall...
netsh advfirewall firewall delete rule name="FiveM UDP Shield - UDP" >nul 2>&1
netsh advfirewall firewall delete rule name="FiveM UDP Shield - TCP" >nul 2>&1
netsh advfirewall firewall delete rule name="FiveM UDP Shield - Panel" >nul 2>&1

echo [####################] 100%% Shield parado e portas libertadas.
echo Os ficheiros, a configuracao e o snippet do server.cfg continuam em:
echo C:\ProgramData\FiveMUdpShield
pause
exit /b 0
