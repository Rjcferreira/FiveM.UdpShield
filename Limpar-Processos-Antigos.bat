@echo off
setlocal EnableExtensions
title FiveM UDP Shield - Limpeza de Processos Antigos
color 0B

fltmc >nul 2>&1
if errorlevel 1 (
  echo A solicitar permissoes de Administrador...
  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

if defined SHIELD_BATCH_LOGGED goto logging_ready
set "SHIELD_BATCH_LOGGED=1"
set "SHIELD_BATCH_PATH=%~f0"
set "SHIELD_LOG_DIR=C:\ProgramData\FiveMUdpShield\logs"
if not exist "%SHIELD_LOG_DIR%" mkdir "%SHIELD_LOG_DIR%" >nul 2>&1
for /f "delims=" %%T in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "SHIELD_BATCH_LOG=%SHIELD_LOG_DIR%\cleanup-%%T.log"
powershell -NoProfile -ExecutionPolicy Bypass -Command "& $env:ComSpec /d /c ('\"' + $env:SHIELD_BATCH_PATH + '\"') 2>&1 | Tee-Object -FilePath $env:SHIELD_BATCH_LOG -Append; exit $LASTEXITCODE"
exit /b %errorlevel%
:logging_ready
echo Log desta limpeza: %SHIELD_BATCH_LOG%

echo ========================================================
echo   FiveM UDP Shield - Limpeza de Processos Antigos
echo ========================================================
echo.
echo Este processo encerra apenas componentes associados ao
echo FiveM UDP Shield. O FXServer e os ficheiros nao sao apagados.
echo.

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$raw=Get-Content -LiteralPath '%~f0' -Raw; $marker='# POWERSHELL-SHIELD-CLEANUP'; $at=$raw.LastIndexOf($marker); if($at -lt 0){throw 'Bloco de limpeza nao encontrado.'}; Invoke-Expression $raw.Substring($at+$marker.Length)"
set "RESULT=%ERRORLEVEL%"

echo.
if "%RESULT%"=="0" (
  echo Limpeza concluida. Podes agora executar Ligar.bat ou Atualizar.bat.
) else (
  echo A limpeza terminou com avisos. Consulta o relatorio apresentado acima.
)
echo.
pause
exit /b %RESULT%

# POWERSHELL-SHIELD-CLEANUP
$ErrorActionPreference = 'SilentlyContinue'
$pattern = '(?i)(FiveM[ ._-]*UDP[ ._-]*Shield|FiveM\.UdpShield|FiveMUdpShield)'
$processPattern = '(?i)(FiveM[._-]?UdpShield\.(exe|dll|csproj)|FiveM[ ._-]*UDP[ ._-]*Shield\.(exe|dll)|UdpShield\.(exe|dll))'
$removedTasks = 0
$removedServices = 0
$removedRunEntries = 0
$stoppedProcesses = 0

function Show-Progress([int]$Percent, [string]$Text) {
    $filled = [Math]::Floor($Percent / 5)
    $bar = ('#' * $filled).PadRight(20, '-')
    Write-Host ('[{0}] {1,3}%  {2}' -f $bar, $Percent, $Text) -ForegroundColor Cyan
}

Show-Progress 10 'A localizar tarefas agendadas antigas...'
$tasks = Get-ScheduledTask | Where-Object {
    $actionText = ($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments) $($_.WorkingDirectory)" }) -join ' '
    (($_.TaskName + ' ' + $_.TaskPath + ' ' + $actionText) -match $pattern)
}
foreach ($task in $tasks) {
    Write-Host "  Tarefa removida: $($task.TaskPath)$($task.TaskName)"
    Stop-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
    $removedTasks++
}

Show-Progress 30 'A parar e remover servicos antigos...'
$services = Get-CimInstance Win32_Service | Where-Object {
    (($_.Name + ' ' + $_.DisplayName + ' ' + $_.PathName) -match $pattern)
}
foreach ($service in $services) {
    Write-Host "  Servico removido: $($service.Name)"
    Stop-Service -Name $service.Name -Force -ErrorAction SilentlyContinue
    & sc.exe delete $service.Name | Out-Null
    $removedServices++
}

Show-Progress 50 'A remover entradas de arranque automatico antigas...'
$runKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
)
foreach ($key in $runKeys) {
    if (-not (Test-Path -LiteralPath $key)) { continue }
    $item = Get-ItemProperty -LiteralPath $key
    foreach ($property in $item.PSObject.Properties) {
        if ($property.Name -like 'PS*') { continue }
        if (("$($property.Name) $($property.Value)") -match $pattern) {
            Write-Host "  Entrada removida: $($property.Name)"
            Remove-ItemProperty -LiteralPath $key -Name $property.Name -Force
            $removedRunEntries++
        }
    }
}

Show-Progress 65 'A encerrar todas as instancias antigas do Shield...'
for ($round = 1; $round -le 5; $round++) {
    $targets = Get-CimInstance Win32_Process | Where-Object {
        $_.ProcessId -ne $PID -and (
            $_.Name -match '(?i)^(FiveM[._-]?UdpShield|UdpShield)\.exe$' -or
            $_.ExecutablePath -match $processPattern -or
            $_.CommandLine -match $processPattern
        )
    }
    if (-not $targets) { break }
    foreach ($target in $targets) {
        Write-Host "  Processo encerrado: $($target.Name) PID $($target.ProcessId)"
        Invoke-CimMethod -InputObject $target -MethodName Terminate | Out-Null
        $stoppedProcesses++
    }
    Start-Sleep -Milliseconds 400
}

Show-Progress 80 'A confirmar processos, listeners e portas conhecidas...'
$remaining = @(Get-CimInstance Win32_Process | Where-Object {
    $_.ProcessId -ne $PID -and (
        $_.Name -match '(?i)^(FiveM[._-]?UdpShield|UdpShield)\.exe$' -or
        $_.ExecutablePath -match $processPattern -or
        $_.CommandLine -match $processPattern
    )
})

$knownPorts = @(30120, 30121, 8080, 8081)
$listeners = @()
$listeners += Get-NetUDPEndpoint | Where-Object { $_.LocalPort -in $knownPorts } | ForEach-Object {
    [pscustomobject]@{ Protocol='UDP'; Address=$_.LocalAddress; Port=$_.LocalPort; Pid=$_.OwningProcess }
}
$listeners += Get-NetTCPConnection -State Listen | Where-Object { $_.LocalPort -in $knownPorts } | ForEach-Object {
    [pscustomobject]@{ Protocol='TCP'; Address=$_.LocalAddress; Port=$_.LocalPort; Pid=$_.OwningProcess }
}

Show-Progress 100 'Limpeza terminada.'
Write-Host ''
Write-Host 'Resumo:' -ForegroundColor White
Write-Host "  Tarefas removidas:          $removedTasks"
Write-Host "  Servicos removidos:         $removedServices"
Write-Host "  Entradas de arranque:       $removedRunEntries"
Write-Host "  Processos encerrados:       $stoppedProcesses"
Write-Host "  Instancias Shield restantes: $($remaining.Count)"

if ($listeners.Count -gt 0) {
    Write-Host ''
    Write-Host 'Portas conhecidas ainda ocupadas por outras aplicacoes:' -ForegroundColor Yellow
    foreach ($listener in ($listeners | Sort-Object Protocol, Port, Pid -Unique)) {
        $owner = Get-Process -Id $listener.Pid -ErrorAction SilentlyContinue
        $ownerName = if ($owner) { $owner.ProcessName } else { 'processo desconhecido' }
        Write-Host ("  {0} {1}:{2} - PID {3} ({4})" -f $listener.Protocol, $listener.Address, $listener.Port, $listener.Pid, $ownerName)
    }
    Write-Host 'Estas aplicacoes nao foram terminadas por seguranca.' -ForegroundColor Yellow
}

if ($remaining.Count -gt 0) {
    Write-Host ''
    Write-Host 'AVISO: ainda existem instancias do Shield que o Windows nao permitiu encerrar.' -ForegroundColor Red
    foreach ($item in $remaining) { Write-Host "  $($item.Name) PID $($item.ProcessId)" }
    exit 2
}

exit 0
