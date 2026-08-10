@echo off
setlocal EnableExtensions EnableDelayedExpansion
title FiveM UDP Shield - Instalacao Automatica
cd /d "%~dp0"

set "INSTALL_DIR=C:\ProgramData\FiveMUdpShield"
set "BUILD_DIR=%INSTALL_DIR%\build"
set "PUBLISH_DIR=%INSTALL_DIR%\publish"
set "DOTNET_DIR=%INSTALL_DIR%\dotnet"
set "DOTNET_EXE=%DOTNET_DIR%\dotnet.exe"
set "APP_EXE=%INSTALL_DIR%\FiveM.UdpShield.exe"
set "PREBUILT_EXE=%~dp0FiveM.UdpShield.exe"
set "TASK_NAME=FiveM UDP Shield"
set "CONFIG_FILE=%INSTALL_DIR%\config.json"
set "BACKUP_ROOT=C:\ProgramData\FiveMUdpShield-Backups"
set "PANEL_PORT=8080"
set "PUBLIC_PORT=30120"
set "PUBLIC_BIND="
set "GAME_PORT=30121"
set "PANEL_BIND="
set "PANEL_URL="

fltmc >nul 2>&1
if errorlevel 1 goto elevate
goto admin

:elevate
echo A solicitar permissoes de Administrador...
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
if errorlevel 1 (
  echo ERRO: O pedido de Administrador foi recusado.
  pause
)
exit /b

:admin
if defined SHIELD_BATCH_LOGGED goto logging_ready
set "SHIELD_BATCH_LOGGED=1"
set "SHIELD_BATCH_PATH=%~f0"
set "SHIELD_LOG_DIR=C:\ProgramData\FiveMUdpShield\logs"
if not exist "%SHIELD_LOG_DIR%" mkdir "%SHIELD_LOG_DIR%" >nul 2>&1
for /f "delims=" %%T in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "SHIELD_BATCH_LOG=%SHIELD_LOG_DIR%\install-%%T.log"
powershell -NoProfile -ExecutionPolicy Bypass -Command "& $env:ComSpec /d /c ('\"' + $env:SHIELD_BATCH_PATH + '\"') 2>&1 | Tee-Object -FilePath $env:SHIELD_BATCH_LOG -Append; exit $LASTEXITCODE"
exit /b %errorlevel%
:logging_ready
echo Log desta instalacao: %SHIELD_BATCH_LOG%
echo ========================================================
echo       FiveM UDP Shield - Instalacao Plug and Play
echo ========================================================
echo.

if /i not "%PROCESSOR_ARCHITECTURE%"=="AMD64" if /i not "%PROCESSOR_ARCHITEW6432%"=="AMD64" goto unsupported_os
where powershell.exe >nul 2>&1 || goto missing_windows_component
where schtasks.exe >nul 2>&1 || goto missing_windows_component
where netsh.exe >nul 2>&1 || goto missing_windows_component
where sc.exe >nul 2>&1 || goto missing_windows_component
for /f "usebackq delims=" %%V in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "(Get-CimInstance Win32_OperatingSystem).BuildNumber"`) do set "OS_BUILD=%%V"
for /f "usebackq delims=" %%V in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "(Get-CimInstance Win32_OperatingSystem).Caption"`) do set "OS_CAPTION=%%V"
for /f "usebackq delims=" %%V in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "(Get-CimInstance Win32_OperatingSystem).ProductType"`) do set "OS_PRODUCT_TYPE=%%V"
if not defined OS_BUILD goto unsupported_os
if !OS_BUILD! LSS 14393 goto unsupported_version
echo Sistema detetado: !OS_CAPTION! ^(build !OS_BUILD!^)
if "!OS_PRODUCT_TYPE!"=="1" echo AVISO: Este computador nao e Windows Server. A instalacao continuara apenas para teste.
for %%I in ("%~dp0.") do set "SOURCE_DIR=%%~fI"
if /i "!SOURCE_DIR!"=="%INSTALL_DIR%" goto source_inside_install
if not exist "%~dp0wwwroot\index.html" goto incomplete_package
if not exist "%~dp0wwwroot\i18n.js" goto incomplete_package
if not exist "%~dp0wwwroot\defense-map.png" goto incomplete_package

echo [##------------------] 10%%  A preparar o Windows Server e as permissoes...
if not exist "%INSTALL_DIR%" mkdir "%INSTALL_DIR%" || goto folder_failed
if not exist "%INSTALL_DIR%\wwwroot" mkdir "%INSTALL_DIR%\wwwroot" || goto folder_failed
if not exist "%BUILD_DIR%\wwwroot" mkdir "%BUILD_DIR%\wwwroot" || goto folder_failed
sc config Schedule start= auto >nul 2>&1
sc start Schedule >nul 2>&1
sc config MpsSvc start= auto >nul 2>&1
sc start MpsSvc >nul 2>&1
icacls "%INSTALL_DIR%" /inheritance:e /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F >nul 2>&1

echo [####----------------] 20%%  A remover versoes anteriores e libertar recursos...
schtasks /end /tn "%TASK_NAME%" >nul 2>&1
schtasks /delete /tn "%TASK_NAME%" /f >nul 2>&1
sc stop FiveMUdpShield >nul 2>&1
sc delete FiveMUdpShield >nul 2>&1
sc stop "FiveM UDP Shield" >nul 2>&1
sc delete "FiveM UDP Shield" >nul 2>&1
taskkill /im FiveM.UdpShield.exe /f >nul 2>&1
timeout /t 2 /nobreak >nul
tasklist /fi "IMAGENAME eq FiveM.UdpShield.exe" 2>nul | find /i "FiveM.UdpShield.exe" >nul
if not errorlevel 1 goto process_failed

netsh advfirewall firewall delete rule name="FiveM UDP Shield - UDP" >nul 2>&1
netsh advfirewall firewall delete rule name="FiveM UDP Shield - TCP" >nul 2>&1
netsh advfirewall firewall delete rule name="FiveM UDP Shield - Panel" >nul 2>&1

if defined PRESERVE_CONFIG goto preserve_existing_config
if exist "%CONFIG_FILE%" (
  if not exist "%BACKUP_ROOT%" mkdir "%BACKUP_ROOT%" >nul 2>&1
  powershell -NoProfile -ExecutionPolicy Bypass -Command "$stamp=Get-Date -Format 'yyyyMMdd-HHmmss'; Copy-Item -LiteralPath '%CONFIG_FILE%' -Destination (Join-Path '%BACKUP_ROOT%' ('config-before-reinstall-'+$stamp+'.json')) -Force" >nul 2>&1
  echo       Configuracao anterior guardada em %BACKUP_ROOT%.
)
del /f /q "%CONFIG_FILE%" >nul 2>&1

:preserve_existing_config
del /f /q "%APP_EXE%" >nul 2>&1
if exist "%INSTALL_DIR%\wwwroot" rmdir /s /q "%INSTALL_DIR%\wwwroot"
if exist "%BUILD_DIR%" rmdir /s /q "%BUILD_DIR%"
if exist "%PUBLISH_DIR%" rmdir /s /q "%PUBLISH_DIR%"
if not defined PRESERVE_CONFIG if exist "%DOTNET_DIR%" rmdir /s /q "%DOTNET_DIR%"
if not exist "%INSTALL_DIR%\wwwroot" mkdir "%INSTALL_DIR%\wwwroot" || goto folder_failed
if not exist "%BUILD_DIR%\wwwroot" mkdir "%BUILD_DIR%\wwwroot" || goto folder_failed
icacls "%INSTALL_DIR%" /inheritance:e /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F >nul 2>&1

echo [######--------------] 30%%  A instalar os ficheiros do painel...
copy /y "%~dp0wwwroot\index.html" "%INSTALL_DIR%\wwwroot\index.html" >nul || goto web_copy_failed
copy /y "%~dp0wwwroot\i18n.js" "%INSTALL_DIR%\wwwroot\i18n.js" >nul || goto web_copy_failed
copy /y "%~dp0wwwroot\defense-map.png" "%INSTALL_DIR%\wwwroot\defense-map.png" >nul || goto web_copy_failed
copy /y "%~dp0README.md" "%INSTALL_DIR%\README.md" >nul 2>&1
copy /y "%~dp0TERMOS-E-DIREITOS.txt" "%INSTALL_DIR%\TERMOS-E-DIREITOS.txt" >nul 2>&1

echo [########------------] 40%%  A preparar o executavel autonomo...
if not exist "%PREBUILT_EXE%" goto compile_fallback
powershell -NoProfile -ExecutionPolicy Bypass -Command "if ((Test-Path '%~dp0Program.cs') -and ((Get-Item '%~dp0Program.cs').LastWriteTimeUtc -gt (Get-Item '%PREBUILT_EXE%').LastWriteTimeUtc)) { exit 1 } else { exit 0 }" >nul 2>&1
if errorlevel 1 goto compile_fallback
echo       Executavel win-x64 self-contained encontrado. Nao e necessario instalar .NET.
copy /y "%PREBUILT_EXE%" "%APP_EXE%" >nul || goto exe_copy_failed
goto configure_windows

:compile_fallback
echo [#########-----------] 45%%  A preparar a compilacao de contingencia...
echo       O executavel pre-compilado nao existe ou o codigo-fonte foi alterado.
echo       A instalar automaticamente o SDK .NET 8 para recompilar...
if not exist "%~dp0Program.cs" goto missing_source
if not exist "%~dp0FiveM.UdpShield.csproj" goto missing_source
copy /y "%~dp0FiveM.UdpShield.csproj" "%BUILD_DIR%\FiveM.UdpShield.csproj" >nul || goto copy_failed
copy /y "%~dp0Program.cs" "%BUILD_DIR%\Program.cs" >nul || goto copy_failed
copy /y "%~dp0wwwroot\index.html" "%BUILD_DIR%\wwwroot\index.html" >nul || goto copy_failed
copy /y "%~dp0wwwroot\i18n.js" "%BUILD_DIR%\wwwroot\i18n.js" >nul || goto copy_failed
copy /y "%~dp0wwwroot\defense-map.png" "%BUILD_DIR%\wwwroot\defense-map.png" >nul || goto copy_failed

set "DOTNET_CMD="
if exist "%DOTNET_EXE%" set "DOTNET_CMD=%DOTNET_EXE%"
if defined DOTNET_CMD goto publish
if exist "%ProgramFiles%\dotnet\dotnet.exe" (
  "%ProgramFiles%\dotnet\dotnet.exe" --list-sdks | findstr /b "8." >nul 2>&1
  if not errorlevel 1 set "DOTNET_CMD=%ProgramFiles%\dotnet\dotnet.exe"
)
if defined DOTNET_CMD goto publish
where dotnet >nul 2>&1
if not errorlevel 1 (
  dotnet --list-sdks | findstr /b "8." >nul 2>&1
  if not errorlevel 1 set "DOTNET_CMD=dotnet"
)
if defined DOTNET_CMD goto publish

powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -UseBasicParsing 'https://dot.net/v1/dotnet-install.ps1' -OutFile '%TEMP%\dotnet-install-fivem-shield.ps1'"
if errorlevel 1 goto download_failed
powershell -NoProfile -ExecutionPolicy Bypass -File "%TEMP%\dotnet-install-fivem-shield.ps1" -Channel 8.0 -Quality GA -InstallDir "%DOTNET_DIR%" -NoPath
if errorlevel 1 goto dependency_failed
set "DOTNET_CMD=%DOTNET_EXE%"

:publish
echo [##########----------] 50%%  A compilar o executavel autonomo...
"%DOTNET_CMD%" publish "%BUILD_DIR%\FiveM.UdpShield.csproj" -c Release -r win-x64 --self-contained true -o "%PUBLISH_DIR%" /p:PublishSingleFile=true -t:Rebuild
if errorlevel 1 goto build_failed
copy /y "%PUBLISH_DIR%\FiveM.UdpShield.exe" "%APP_EXE%" >nul || goto exe_copy_failed

:configure_windows
echo [############--------] 60%%  A configurar o arranque automatico...
if not exist "%APP_EXE%" goto exe_copy_failed
powershell -NoProfile -ExecutionPolicy Bypass -Command "$a=New-ScheduledTaskAction -Execute '%APP_EXE%' -WorkingDirectory '%INSTALL_DIR%'; $t=New-ScheduledTaskTrigger -AtStartup; $s=New-ScheduledTaskSettingsSet -StartWhenAvailable -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries; Register-ScheduledTask -TaskName '%TASK_NAME%' -Action $a -Trigger $t -Settings $s -User 'SYSTEM' -RunLevel Highest -Force | Out-Null" >nul 2>&1
if errorlevel 1 (
  echo       O modo avancado nao esta disponivel. A aplicar tarefa ONSTART compativel...
  schtasks /create /tn "%TASK_NAME%" /sc ONSTART /ru SYSTEM /rl HIGHEST /tr "%APP_EXE%" /f >nul
  if errorlevel 1 goto task_failed
)
schtasks /query /tn "%TASK_NAME%" >nul 2>&1
if errorlevel 1 goto task_failed
schtasks /run /tn "%TASK_NAME%" >nul
if errorlevel 1 start "FiveM UDP Shield" /d "%INSTALL_DIR%" "%APP_EXE%"

echo [##############------] 70%%  A gerar a topologia independente do FiveM...
set "CONFIG_READY="
for /l %%I in (1,1,30) do (
  if exist "%CONFIG_FILE%" set "CONFIG_READY=1"
  if not defined CONFIG_READY timeout /t 1 /nobreak >nul
)
if exist "%CONFIG_FILE%" (
  for /f "usebackq delims=" %%P in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try { (Get-Content -Raw '%CONFIG_FILE%' | ConvertFrom-Json).PanelPort } catch { 8080 }"`) do set "PANEL_PORT=%%P"
  for /f "usebackq delims=" %%P in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try { (Get-Content -Raw '%CONFIG_FILE%' | ConvertFrom-Json).PublicPort } catch { 30120 }"`) do set "PUBLIC_PORT=%%P"
  for /f "usebackq delims=" %%P in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try { (Get-Content -Raw '%CONFIG_FILE%' | ConvertFrom-Json).PublicBindAddress } catch { '' }"`) do set "PUBLIC_BIND=%%P"
  for /f "usebackq delims=" %%P in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try { (Get-Content -Raw '%CONFIG_FILE%' | ConvertFrom-Json).GamePort } catch { 30121 }"`) do set "GAME_PORT=%%P"
  for /f "usebackq delims=" %%P in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try { (Get-Content -Raw '%CONFIG_FILE%' | ConvertFrom-Json).PanelBindAddress } catch { '' }"`) do set "PANEL_BIND=%%P"
)
if not defined PANEL_BIND goto panel_address_failed
if not defined PUBLIC_BIND goto panel_address_failed
set "PANEL_URL=http://!PANEL_BIND!:!PANEL_PORT!"

echo [################----] 80%%  A verificar configuracoes opcionais do FiveM...
tasklist /fi "IMAGENAME eq FXServer.exe" 2>nul | find /i "FXServer.exe" >nul
if errorlevel 1 (
  echo       FXServer.exe esta desligado. Isto e normal durante a preparacao.
  echo       O painel tentara ler endpoint_add_udp diretamente do server.cfg.
  echo       Se nao encontrar o ficheiro, usa a porta interna padrao 30121.
  echo       Nao inicies o FiveM em UDP 30120 enquanto o Shield estiver ativo.
) else (
  echo       FXServer encontrado. O painel confirmara o endpoint UDP detetado.
)

echo [##################--] 90%%  A configurar firewall e verificar o painel...
netsh advfirewall firewall delete rule name="FiveM UDP Shield - UDP" >nul 2>&1
netsh advfirewall firewall delete rule name="FiveM UDP Shield - TCP" >nul 2>&1
netsh advfirewall firewall delete rule name="FiveM UDP Shield - Panel" >nul 2>&1
netsh advfirewall firewall add rule name="FiveM UDP Shield - UDP" dir=in action=allow protocol=UDP localip=!PUBLIC_BIND! localport=!PUBLIC_PORT! profile=any >nul
netsh advfirewall firewall add rule name="FiveM UDP Shield - TCP" dir=in action=allow protocol=TCP localip=!PUBLIC_BIND! localport=!PUBLIC_PORT! profile=any >nul

set "PANEL_READY="
for /l %%I in (1,1,30) do (
  powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $r=Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 '!PANEL_URL!/api/integrity'; if ($r.StatusCode -eq 200) { exit 0 } } catch {}; exit 1" >nul 2>&1
  if not errorlevel 1 set "PANEL_READY=1"
  if defined PANEL_READY goto panel_verified
  timeout /t 1 /nobreak >nul
)
goto panel_failed

:panel_verified
echo [####################] 100%% Instalacao e verificacao concluidas.
powershell -NoProfile -ExecutionPolicy Bypass -Command "$d=[Environment]::GetFolderPath('CommonDesktopDirectory'); $p=Join-Path $d 'FiveM UDP Shield.url'; Set-Content -LiteralPath $p -Encoding ASCII -Value @('[InternetShortcut]','URL=!PANEL_URL!','IconFile=!APP_EXE!','IconIndex=0')" >nul 2>&1
start "" "!PANEL_URL!" >nul 2>&1
echo.
echo ========================================================
echo  INSTALACAO CONCLUIDA
echo ========================================================
echo  Painel local: !PANEL_URL!
echo  Endpoint TCP/UDP publico local: !PUBLIC_BIND!:!PUBLIC_PORT!
echo  Porta TCP/UDP interna para o server.cfg: !GAME_PORT!
echo  Snippet gerado: %INSTALL_DIR%\FiveM-UDP-Shield-endpoints.cfg
echo  Instalacao: %INSTALL_DIR%
echo  Arranque automatico: ATIVO
echo  Conta de execucao: SYSTEM ^(nao requer login RDP^)
echo  Recuperacao: ate 999 reinicios automaticos, intervalo de 1 minuto
echo  Estado inicial: PENDENTE ate confirmares a configuracao
echo ========================================================
echo.
echo Abre o painel dentro da sessao RDP desta VPS.
echo O Shield nao depende do FXServer para configurar ou ativar a porta publica.
echo Confirma os valores, guarda, ativa o Shield e copia o snippet para o server.cfg.
pause
exit /b 0

:unsupported_os
echo ERRO: Esta distribuicao requer Windows Server de 64 bits (x64).
goto failure
:unsupported_version
echo ERRO: Esta versao do Windows Server e demasiado antiga ^(build !OS_BUILD!^).
echo Utiliza Windows Server 2016, 2019, 2022 ou 2025 de 64 bits.
goto failure
:missing_windows_component
echo ERRO: Faltam componentes essenciais do Windows Server ^(PowerShell, Task Scheduler, Service Control ou Firewall^).
echo Repara a instalacao do Windows Server antes de executar o Shield.
goto failure
:source_inside_install
echo ERRO: Nao extraias o ZIP diretamente em %INSTALL_DIR%.
echo Extrai-o para o Ambiente de Trabalho ou outra pasta e executa Ligar.bat novamente.
goto failure
:incomplete_package
echo ERRO: O pacote esta incompleto. Extrai o ZIP completo antes de executar Ligar.bat.
goto failure
:folder_failed
echo ERRO: Nao foi possivel criar %INSTALL_DIR%. Confirma as permissoes de Administrador.
goto failure
:process_failed
echo ERRO: Uma versao antiga continua ativa. Termina FiveM.UdpShield.exe e tenta novamente.
goto failure
:web_copy_failed
echo ERRO: Nao foi possivel instalar os ficheiros do painel web.
goto failure
:exe_copy_failed
echo ERRO: Nao foi possivel instalar o executavel autonomo.
goto failure
:missing_source
echo ERRO: Nao existe executavel pre-compilado nem codigo-fonte completo para recompilar.
goto failure
:copy_failed
echo ERRO: Nao foi possivel preparar os ficheiros para compilacao.
goto failure
:download_failed
echo ERRO: Nao foi possivel descarregar o SDK .NET 8. Confirma Internet e TLS 1.2.
goto failure
:dependency_failed
echo ERRO: A instalacao automatica do SDK .NET 8 falhou.
goto failure
:build_failed
echo ERRO: A compilacao do executavel falhou. Consulta as mensagens acima.
goto failure
:task_failed
echo ERRO: O Windows nao permitiu criar a tarefa de arranque automatico.
goto failure
:panel_failed
echo ERRO: O executavel arrancou, mas o painel nao respondeu.
echo Endpoint testado: !PANEL_URL!
echo Estado do processo:
tasklist /fi "IMAGENAME eq FiveM.UdpShield.exe" 2>nul | find /i "FiveM.UdpShield.exe"
echo Processo que ocupa TCP !PANEL_PORT!:
netstat -ano -p tcp | findstr /r /c:":!PANEL_PORT! .*LISTENING"
if exist "%INSTALL_DIR%\startup-error.log" (
  echo.
  echo Ultimo diagnostico da aplicacao:
  type "%INSTALL_DIR%\startup-error.log"
)
echo.
echo Corrige a causa indicada acima e executa Atualizar.bat.
:panel_address_failed
if not defined PANEL_BIND echo ERRO: Nao foi detetada uma interface IPv4 ativa nesta maquina.
if not defined PUBLIC_BIND echo ERRO: Nao foi detetado o IPv4 de escuta UDP nesta maquina.
:failure
echo.
echo A instalacao nao foi concluida.
pause
exit /b 1
