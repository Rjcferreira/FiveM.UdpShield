@echo off
setlocal EnableExtensions EnableDelayedExpansion
title Atualizar FiveM UDP Shield
cd /d "%~dp0"

set "INSTALL_DIR=C:\ProgramData\FiveMUdpShield"
set "APP_EXE=%INSTALL_DIR%\FiveM.UdpShield.exe"
set "CONFIG_FILE=%INSTALL_DIR%\config.json"
set "TASK_NAME=FiveM UDP Shield"
set "OLD_PUBLIC_PORT=30120"
set "OLD_PANEL_PORT=8080"

fltmc >nul 2>&1
if errorlevel 1 (
  echo [#-------------------] 5%%   A pedir permissoes de Administrador...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

if defined SHIELD_BATCH_LOGGED goto logging_ready
set "SHIELD_BATCH_LOGGED=1"
set "SHIELD_BATCH_PATH=%~f0"
set "SHIELD_LOG_DIR=C:\ProgramData\FiveMUdpShield\logs"
if not exist "%SHIELD_LOG_DIR%" mkdir "%SHIELD_LOG_DIR%" >nul 2>&1
for /f "delims=" %%T in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "SHIELD_BATCH_LOG=%SHIELD_LOG_DIR%\update-%%T.log"
powershell -NoProfile -ExecutionPolicy Bypass -Command "& $env:ComSpec /d /c ('\"' + $env:SHIELD_BATCH_PATH + '\"') 2>&1 | Tee-Object -FilePath $env:SHIELD_BATCH_LOG -Append; exit $LASTEXITCODE"
exit /b %errorlevel%
:logging_ready
echo Log desta atualizacao: %SHIELD_BATCH_LOG%

echo ========================================================
echo       FiveM UDP Shield - Atualizacao Segura
echo ========================================================
echo.
echo [##------------------] 10%%  A ler a configuracao e portas anteriores...
if exist "%CONFIG_FILE%" (
  for /f "usebackq delims=" %%P in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try { (Get-Content -Raw '%CONFIG_FILE%' | ConvertFrom-Json).PublicPort } catch { 30120 }"`) do set "OLD_PUBLIC_PORT=%%P"
  for /f "usebackq delims=" %%P in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try { (Get-Content -Raw '%CONFIG_FILE%' | ConvertFrom-Json).PanelPort } catch { 8080 }"`) do set "OLD_PANEL_PORT=%%P"
)
echo       UDP anterior: !OLD_PUBLIC_PORT!  Painel anterior: !OLD_PANEL_PORT!

echo [#####---------------] 25%%  A encerrar tarefas, servicos e processos antigos...
schtasks /end /tn "%TASK_NAME%" >nul 2>&1
schtasks /delete /tn "%TASK_NAME%" /f >nul 2>&1
sc stop FiveMUdpShield >nul 2>&1
sc delete FiveMUdpShield >nul 2>&1
sc stop "FiveM UDP Shield" >nul 2>&1
sc delete "FiveM UDP Shield" >nul 2>&1
taskkill /im FiveM.UdpShield.exe /f >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -Command "$target='%APP_EXE%'; Get-CimInstance Win32_Process | Where-Object { $_.Name -ieq 'FiveM.UdpShield.exe' -or $_.ExecutablePath -ieq $target } | ForEach-Object { Invoke-CimMethod -InputObject $_ -MethodName Terminate | Out-Null }" >nul 2>&1

echo [########------------] 40%%  A aguardar pela libertacao das portas antigas...
for /l %%I in (1,1,20) do (
  tasklist /fi "IMAGENAME eq FiveM.UdpShield.exe" 2>nul | find /i "FiveM.UdpShield.exe" >nul
  if errorlevel 1 goto old_process_stopped
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Sleep -Milliseconds 250" >nul 2>&1
)
goto process_failed

:old_process_stopped
netsh advfirewall firewall delete rule name="FiveM UDP Shield - UDP" >nul 2>&1
netsh advfirewall firewall delete rule name="FiveM UDP Shield - TCP" >nul 2>&1
netsh advfirewall firewall delete rule name="FiveM UDP Shield - Panel" >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ports=@(!OLD_PUBLIC_PORT!,!OLD_PANEL_PORT!); $owners=@(); $owners += Get-NetUDPEndpoint -ErrorAction SilentlyContinue | Where-Object LocalPort -in $ports | Select-Object -ExpandProperty OwningProcess; $owners += Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object LocalPort -in $ports | Select-Object -ExpandProperty OwningProcess; foreach($id in $owners | Select-Object -Unique){ $p=Get-Process -Id $id -ErrorAction SilentlyContinue; if($p -and $p.ProcessName -ieq 'FiveM.UdpShield'){ Stop-Process -Id $id -Force -ErrorAction SilentlyContinue } }" >nul 2>&1

echo [##########----------] 50%%  Portas antigas do Shield libertadas.
echo [############--------] 60%%  A confirmar os ficheiros obrigatorios...
if not exist "%~dp0Program.cs" goto missing
if not exist "%~dp0FiveM.UdpShield.csproj" goto missing
if not exist "%~dp0wwwroot\index.html" goto missing
if not exist "%~dp0wwwroot\defense-map.png" goto missing_map
if not exist "%~dp0wwwroot\i18n.js" goto missing_i18n
if not exist "C:\ProgramData" goto programdata_missing

echo [##############------] 70%%  A iniciar a instalacao da nova versao...
echo       A configuracao desta VPS sera preservada.
set "PRESERVE_CONFIG=1"
call "%~dp0Ligar.bat"
if errorlevel 1 goto update_failed
echo [####################] 100%% Atualizacao concluida e processos antigos removidos.
exit /b 0

:process_failed
echo [!!!!!!!!!!----------] ERRO: um processo antigo do Shield nao encerrou.
echo Fecha FiveM.UdpShield.exe no Gestor de Tarefas e tenta novamente.
pause
exit /b 1

:missing_map
echo ERRO: Falta wwwroot\defense-map.png nesta pasta.
pause
exit /b 1

:missing_i18n
echo ERRO: Falta wwwroot\i18n.js nesta pasta.
pause
exit /b 1

:missing
echo ERRO: A pasta do projeto esta incompleta.
pause
exit /b 1

:programdata_missing
echo ERRO: A pasta C:\ProgramData nao esta disponivel neste Windows.
pause
exit /b 1

:update_failed
echo ERRO: A nova instalacao nao terminou corretamente.
pause
exit /b 1
