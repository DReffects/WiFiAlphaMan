@echo off
setlocal EnableDelayedExpansion
rem Startet WiFiAlphaman als reinen VPN-Client.
rem Ab WiFiman 1.3.0 vergibt der Dienst einen Token nur einmalig ueber eine Pipe
rem und beendet sich ohne Handshake nach ~7,5 s. Deshalb startet der Bootstrap
rem den Dienst neu und holt den Token sofort, bevor die WiFiman-GUI ihn belegt.
rem Dafuer sind Adminrechte noetig (UAC), damit der Dienst beendet werden kann.

set "PRESENCE=%~dp0wifiman-desktop.exe"
set "SCRIPT=%~dp0WiFiAlphaman.ps1"

rem Mark-of-the-Web entfernen: verhindert die Windows-Sicherheitswarnung
rem "Der Herausgeber konnte nicht verifiziert werden" nach Download/Kopie.
powershell.exe -NoProfile -WindowStyle Hidden -Command "Unblock-File -LiteralPath '%~f0' -ErrorAction SilentlyContinue; Unblock-File -LiteralPath '%~dp0WiFiAlphaman.ps1' -ErrorAction SilentlyContinue" >nul 2>&1

"%SystemRoot%\System32\fltmc.exe" >nul 2>&1
if errorlevel 1 (
    rem Erhoehung ohne erneuten Start dieser .cmd: PowerShell wird direkt mit
    rem dem Bootstrap beauftragt. Dadurch kann keine zweite Sicherheitswarnung
    rem fuer dieses Skript auftreten, und es wird nichts nach %%TEMP%% kopiert.
    powershell.exe -NoProfile -WindowStyle Hidden -Command "$q=[char]34; $ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'; $a='-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File '+$q+'%~dp0WiFiAlphaman.ps1'+$q+' -Bootstrap -SuperviseApp '+$q+'%~dp0wifiman-desktop.exe'+$q; Start-Process -FilePath $ps -Verb RunAs -ArgumentList $a -WindowStyle Hidden"
    exit /b
)

start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%SCRIPT%" -Bootstrap -SuperviseApp "%PRESENCE%"
exit /b
