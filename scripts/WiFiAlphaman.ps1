#Requires -Version 5.1
<#
.SYNOPSIS
    Interaktive Oberfläche für WiFiman Desktop als reinen Teleport-VPN-Client.

.DESCRIPTION
    Spricht die lokale Daemon-API direkt an (127.0.0.1:63150) und benötigt weder
    die WiFiman-GUI noch den Patch. Dark-Mode-Oberfläche mit ASCII-Banner,
    Umschaltung Deutsch/Englisch (automatisch nach Windows-Anzeigesprache).

.PARAMETER Port
    Lokaler API-Port des Dienstes (Standard 63150).

.PARAMETER TimeoutSeconds
    Maximale Wartezeit beim Verbindungsaufbau.

.PARAMETER Language
    auto (Standard), de oder en. auto richtet sich nach der Windows-Anzeigesprache,
    fällt sonst auf Deutsch zurück.

.PARAMETER TestMode
    Erzeugt das Fenster ohne es anzuzeigen, führt einen Datenabruf aus und beendet sich.
#>
[CmdletBinding()]
param(
    [int]$Port = 63150,
    [int]$TimeoutSeconds = 90,
    [ValidateSet('auto', 'de', 'en')][string]$Language = 'auto',
    [switch]$TestMode,
    [Parameter(DontShow)][switch]$SimulateConnect,
    [Parameter(DontShow)][switch]$SimulateDisconnect,
    [Parameter(DontShow)][switch]$FocusTest,
    [Parameter(DontShow)][string]$ScreenshotPath,
    [Parameter(DontShow)][string]$SimulateSecret = 'mock-secret',
    [Parameter(DontShow)][switch]$Supervise,
    [Parameter(DontShow)][string]$SuperviseApp,
    [Parameter(DontShow)][string]$Token,
    [Parameter(DontShow)][switch]$Bootstrap
)

$ErrorActionPreference = 'Stop'

if ($Bootstrap) {
    # Ab 1.3.0: Dienst starten und den Token sofort aus der Pipe holen, bevor
    # der Dienst nach ~7,5 s ohne Handshake wieder beendet.
    $base = $PSScriptRoot
    $appPath = $SuperviseApp
    $appScript = Join-Path $base 'WiFiAlphaman.ps1'
    $bootLog = Join-Path $base 'bootstrap.log'
    function Write-Boot([string]$text) {
        try { [IO.File]::AppendAllText($bootLog, ('{0:HH:mm:ss.fff} {1}' -f (Get-Date), $text) + [Environment]::NewLine) } catch { }
    }
    Write-Boot ('bootstrap start admin=' + ([bool](New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)))

    function Read-DaemonTokenFast([int]$timeoutMs) {
        $deadline = (Get-Date).AddMilliseconds($timeoutMs)
        while ((Get-Date) -lt $deadline) {
            $pipe = $null
            try {
                $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', 'wifiman-desktop', [System.IO.Pipes.PipeDirection]::InOut)
                $connectTask = $pipe.ConnectAsync(250)
                if (-not $connectTask.Wait(400)) { throw 'busy' }
                $buffer = New-Object byte[] 4096
                $readTask = $pipe.ReadAsync($buffer, 0, $buffer.Length)
                if ($readTask.Wait(400)) {
                    $count = $readTask.Result
                    if ($count -gt 0) {
                        $value = ([System.Text.Encoding]::UTF8.GetString($buffer, 0, $count)).Trim([char]0, [char]13, [char]10, ' ')
                        if ($value) { return $value }
                    }
                }
            } catch {
            } finally {
                if ($pipe) { try { $pipe.Dispose() } catch { } }
            }
            Start-Sleep -Milliseconds 150
        }
        return ''
    }

    Get-Process -Name 'wifiman-desktop' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    try { Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\taskkill.exe') -ArgumentList '/f', '/im', 'wifiman-desktopd.exe' -WindowStyle Hidden -Wait -ErrorAction SilentlyContinue | Out-Null } catch { }
    Start-Sleep -Milliseconds 600
    Write-Boot 'daemon beendet'
    try { Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\sc.exe') -ArgumentList 'start', 'wifiman-desktop' -WindowStyle Hidden -Wait -ErrorAction SilentlyContinue | Out-Null } catch { }
    $serviceDeadline = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $serviceDeadline) {
        $service = Get-Service -Name 'wifiman-desktop' -ErrorAction SilentlyContinue
        if ($service -and $service.Status -eq 'Running') { break }
        Start-Sleep -Milliseconds 300
    }
    Write-Boot ('dienststatus=' + [string](Get-Service -Name 'wifiman-desktop' -ErrorAction SilentlyContinue).Status)
    if ([bool](Get-NetTCPConnection -State Listen -LocalPort 63150 -ErrorAction SilentlyContinue)) { Write-Boot 'port63150=offen' } else { Write-Boot 'port63150=zu' }

    Write-Boot 'warte auf token'
    $token = Read-DaemonTokenFast 12000
    Write-Boot ('token1 len=' + $token.Length)
    if (-not $token) {
        # Fallback ohne Dienst: Daemon als Benutzerprozess starten
        Get-Process -Name 'wifiman-desktopd' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        $daemonExe = Join-Path $env:ProgramFiles 'WiFiman Desktop\wifiman-desktopd.exe'
        if (Test-Path -LiteralPath $daemonExe) {
            Start-Process -FilePath $daemonExe -WindowStyle Hidden -ErrorAction SilentlyContinue
        }
        $token = Read-DaemonTokenFast 8000
        Write-Boot ('token2 len=' + $token.Length)
    }

    if ($token) { $env:WIFIMAN_API_TOKEN = $token }
    if (-not (Test-Path -LiteralPath $appPath)) {
        Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Destination $appPath -Force
    }
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList @(
            '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass',
            '-File', ('"' + $appScript + '"'), '-Supervise', '-SuperviseApp', ('"' + $appPath + '"')
        ) -WindowStyle Hidden -ErrorAction Stop
        Write-Boot 'supervisor gestartet'
    } catch {
        Write-Boot ('supervisor fehler: ' + $_.Exception.Message)
    }
    exit 0
}

if ($Supervise) {
    # Versteckter Supervisor: startet die App, oeffnet Browser-Links aus der
    # App (Datei-IPC) und entfernt die Praesenz-Kopie nach dem Beenden.
    $appPath = $SuperviseApp
    $appScript = Join-Path $PSScriptRoot 'WiFiAlphaman.ps1'
    $requestPath = Join-Path $PSScriptRoot 'link.request'
    try { [IO.File]::AppendAllText((Join-Path $PSScriptRoot 'bootstrap.log'), ('{0:HH:mm:ss.fff} supervisor start app={1}' -f (Get-Date), $appPath) + [Environment]::NewLine) } catch { }
    try {
        $app = Start-Process -FilePath $appPath -ArgumentList @(
            '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', $appScript
        ) -PassThru -ErrorAction Stop
    } catch {
        try { [IO.File]::AppendAllText((Join-Path $PSScriptRoot 'bootstrap.log'), ('{0:HH:mm:ss.fff} supervisor app-fehler: {1}' -f (Get-Date), $_.Exception.Message) + [Environment]::NewLine) } catch { }
        exit 1
    }
    if (-not $app) {
        try { [IO.File]::AppendAllText((Join-Path $PSScriptRoot 'bootstrap.log'), ('{0:HH:mm:ss.fff} supervisor: kein App-Prozess' -f (Get-Date)) + [Environment]::NewLine) } catch { }
        exit 1
    }
    while (-not $app.HasExited) {
        if (Test-Path -LiteralPath $requestPath) {
            $url = ''
            try { $url = ([IO.File]::ReadAllText($requestPath)).Trim() } catch { }
            Remove-Item -LiteralPath $requestPath -Force -ErrorAction SilentlyContinue
            if ($url) {
                # Standardbrowser des Benutzers verwenden (kein Chrome-Zwang,
                # kein separates Profil).
                try {
                    # explorer delegiert an die normale Benutzersitzung (kein Admin-Browser).
                    Start-Process -FilePath 'explorer.exe' -ArgumentList $url -ErrorAction Stop
                } catch {
                    try { Start-Process -FilePath $url -ErrorAction Stop } catch { }
                    try {
                        Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList '/d /c start "" "' + $url + '"' -WindowStyle Hidden -ErrorAction Stop
                    } catch {
                    }
                }
            }
        }
        Start-Sleep -Milliseconds 1000
    }
    Start-Sleep -Milliseconds 800
    # Nicht loeschen, wenn inzwischen eine neue Instanz laeuft.
    if (-not (Get-Process -Name 'WiFiman Desktop', 'wifiman-desktop' -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $appPath -Force -ErrorAction SilentlyContinue
    }
    exit 0
}

if (-not $IsWindows -and $env:OS -ne 'Windows_NT') {
    throw 'Diese Oberfläche läuft nur unter Windows.'
}

try {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
} catch {
    throw "WPF konnte nicht geladen werden: $($_.Exception.Message)"
}

try {
    if (-not ('NativeFocus' -as [type])) {
        Add-Type -Namespace Native -Name Focus -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)]
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

[DllImport("user32.dll")]
public static extern IntPtr GetForegroundWindow();

[DllImport("user32.dll")]
public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
'@
    }
} catch {
}

try {
    if (-not ('NativeDpi' -as [type])) {
        Add-Type -Namespace Native -Name Dpi -MemberDefinition @'
[DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
'@
    }
    [void][Native.Dpi]::SetProcessDPIAware()
} catch {
}

# Wird die .ps1 per Doppelklick/„Mit PowerShell ausführen" gestartet, bleibt sonst
# ein Konsolenfenster im Vordergrund und fängt die Tastatureingaben ab.
try {
    if (-not ('NativeConsole' -as [type])) {
        Add-Type -Namespace Native -Name Console -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern IntPtr GetConsoleWindow();

[DllImport("user32.dll")]
public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

[DllImport("user32.dll")]
public static extern bool IsWindowVisible(IntPtr hWnd);
'@
    }
    $consoleHandle = [Native.Console]::GetConsoleWindow()
    if ($consoleHandle -ne [IntPtr]::Zero -and [Native.Console]::IsWindowVisible($consoleHandle)) {
        $parentId = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -ErrorAction SilentlyContinue).ParentProcessId
        $parentName = ''
        if ($parentId) {
            $parentName = (Get-Process -Id $parentId -ErrorAction SilentlyContinue).ProcessName
        }
        if ($parentName -eq 'explorer') {
            [void][Native.Console]::ShowWindow($consoleHandle, 0)
        }
    }
} catch {
}

if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $hostExe = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $arguments = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
        '-Port', $Port, '-TimeoutSeconds', $TimeoutSeconds, '-Language', $Language)
    if ($TestMode) { $arguments += '-TestMode' }
    if ($SimulateConnect) { $arguments += '-SimulateConnect' }
    if ($SimulateDisconnect) { $arguments += '-SimulateDisconnect' }
    if ($FocusTest) { $arguments += '-FocusTest' }
    if ($ScreenshotPath) { $arguments += @('-ScreenshotPath', "`"$ScreenshotPath`"") }
    if ($SimulateSecret) { $arguments += @('-SimulateSecret', "`"$SimulateSecret`"") }
    Start-Process -FilePath $hostExe -ArgumentList $arguments -WindowStyle Hidden
    return
}

# Ein-Instanz-Schutz: ein Doppelklick auf die .cmd erzeugt kein zweites Fenster.
$headlessMode = $TestMode -or $FocusTest -or $SimulateConnect -or $SimulateDisconnect -or $ScreenshotPath
$script:suppressWindowCloseExit = [bool]$headlessMode
if (-not $headlessMode) {
    try {
        $createdNew = $false
        $script:instanceMutex = New-Object System.Threading.Mutex(
            $true, 'Local\WiFiAlphaman.SingleInstance', [ref]$createdNew)
        if (-not $createdNew) {
            # Läuft bereits eine Instanz mit Fenster? Dann nach vorn holen und
            # still beenden. Der Prozessname ist je nach Version
            # wifiman-desktop / WiFiman Desktop / powershell, daher ueber den
            # Fenstertitel suchen. Verwaiste Mutexe ohne Fenster blockieren nicht.
            $existing = $null
            $deadline = (Get-Date).AddSeconds(2)
            while ((Get-Date) -lt $deadline) {
                $existing = Get-Process -ErrorAction SilentlyContinue |
                    Where-Object { $_.Id -ne $PID -and $_.MainWindowTitle -like '*WiFiAlphaman*' } |
                    Select-Object -First 1
                if ($existing) { break }
                Start-Sleep -Milliseconds 250
            }
            if ($existing) {
                try {
                    Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue
                    [Microsoft.VisualBasic.Interaction]::AppActivate($existing.Id)
                } catch {
                }
                exit 0
            }
        }
    } catch {
    }
}

$script:ApiBase = "http://127.0.0.1:$Port"

# Ab 1.3.0 verlangt der Dienst einen Token aus dem Named Pipe; 1.1.3 kennt
# diesen Weg nicht und arbeitet weiter ohne Authorization-Header.
function Get-DaemonToken {
    # Mehrere Versuche: die Pipe wird auch von der WiFiman-GUI genutzt.
    for ($attempt = 0; $attempt -lt 4; $attempt++) {
        $pipe = $null
        try {
            $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', 'wifiman-desktop', [System.IO.Pipes.PipeDirection]::InOut)
            $connectTask = $pipe.ConnectAsync(700)
            if (-not $connectTask.Wait(900)) { throw 'pipe busy' }
            $buffer = New-Object byte[] 4096
            $readTask = $pipe.ReadAsync($buffer, 0, $buffer.Length)
            if ($readTask.Wait(700)) {
                $count = $readTask.Result
                if ($count -gt 0) {
                    $token = ([System.Text.Encoding]::UTF8.GetString($buffer, 0, $count)).Trim([char]0, [char]13, [char]10, ' ')
                    if ($token) { return $token }
                }
            }
        } catch {
        } finally {
            if ($pipe) { try { $pipe.Dispose() } catch { } }
        }
        Start-Sleep -Milliseconds 120
    }
    return ''
}

$script:authToken = ''
$presetToken = $Token
if ([string]::IsNullOrWhiteSpace($presetToken)) { $presetToken = $env:WIFIMAN_API_TOKEN }
$script:Headers = @{ 'X-WiFiman-Client' = '1' }
$script:fastClient = [System.Net.WebClient]::new()
$script:fastClient.Headers.Add('X-WiFiman-Client', '1')
$script:fastClient.Encoding = [System.Text.Encoding]::UTF8

function Update-DaemonAuth {
    $token = Get-DaemonToken
    if ([string]::IsNullOrWhiteSpace($token)) { return $false }
    $script:authToken = $token
    $script:Headers = @{ 'X-WiFiman-Client' = '1'; 'Authorization' = "Bearer $token" }
    $script:fastClient.Headers.Set('Authorization', "Bearer $token")
    return $true
}

if (-not [string]::IsNullOrWhiteSpace($presetToken)) {
    $script:authToken = $presetToken
    $script:Headers = @{ 'X-WiFiman-Client' = '1'; 'Authorization' = "Bearer $presetToken" }
    $script:fastClient.Headers.Set('Authorization', "Bearer $presetToken")
} else {
    $null = Update-DaemonAuth
    for ($authTry = 0; $authTry -lt 4 -and [string]::IsNullOrWhiteSpace($script:authToken); $authTry++) {
        Start-Sleep -Milliseconds 250
        $null = Update-DaemonAuth
    }
}
$script:task = $null
$script:consoles = @()
$script:busy = $false
$script:state = ''
$script:message = $null
$script:Version = 'v0.45'
$script:connectedSecret = ''
$script:desiredSecret = ''
$script:cancelConnect = $false
$script:disconnectAfterTask = $false
$script:userDisconnected = $false
$script:reconnecting = $false
$script:autoReconnectAttempts = 0
$script:connectedAt = [DateTime]::MinValue
$script:nextReconnectAt = [DateTime]::MinValue
$script:trafficSamples = [System.Collections.Generic.List[object]]::new()
$script:liveDownMbps = 0.0
$script:liveUpMbps = 0.0
$script:scriptDir = $PSScriptRoot
$script:sortKey = 'Name'
$script:sortDescending = $false
$script:heightInitialized = $false
$script:downHistory = [System.Collections.Generic.List[double]]::new()
$script:upHistory = [System.Collections.Generic.List[double]]::new()

# ---------------------------------------------------------------- Lokalisierung

$script:strings = @{
    de = @{
        'app.title'            = 'WiFiAlphaMan // VPN-ONLY'
        'banner.sub'           = '// TELEPORT-VPN-STEUERUNG'
        'credit'               = 'VON WWW.RAEBIGER.PRO'
        'title.tagline'        = 'MAKE VPN ALPHA AGAIN'
        'lang'                 = 'SPRACHE'
        'list.title'           = 'TELEPORT-KONSOLEN'
        'list.count'           = '[ {0} ]'
        'col.idx'              = '#'
        'col.name'             = 'NAME'
        'col.model'            = 'MODELL'
        'col.ip'               = 'IP'
        'col.source'           = 'QUELLE'
        'btn.refresh'          = '[ AKTUALISIEREN ]'
        'btn.connect'          = '[ VERBINDEN ]'
        'btn.disconnect'       = '[ TRENNEN ]'
        'btn.selftest'         = '[ SELBSTTEST ]'
        'btn.close'            = '[ SCHLIESSEN ]'
        'state.label'          = 'ZUSTAND'
        'state.established'    = 'VERBUNDEN'
        'state.connecting'     = 'VERBINDE ...'
        'state.disconnecting'  = 'TRENNE ...'
        'state.void'           = 'GETRENNT'
        'state.unknown'        = 'UNBEKANNT'
        'daemon.label'         = 'DAEMON'
        'daemon.online'        = 'ONLINE @ {0}'
        'daemon.offline'       = 'NICHT ERREICHBAR @ {0}'
        'traffic.label'        = 'GESAMT'
        'traffic.value'        = '{0:N2} GB DOWN  |  {1:N2} GB UP'
        'live.label'           = 'LIVE'
        'live.value'           = '{0:N1} Mbps DOWN  |  {1:N1} Mbps UP'
        'source.invitation'    = 'EINLADUNG'
        'source.sso'           = 'SSO'
        'source.local'         = 'LOKAL'
        'msg.ready'            = 'Bereit.'
        'msg.loading'          = 'Lade Konsolen ...'
        'msg.loaded'           = '{0} Konsole(n) geladen.'
        'msg.none'             = 'Keine Teleport-Konsolen bekannt. Einladung einmalig über die offizielle GUI hinzufügen.'
        'msg.select'           = 'Bitte zuerst eine Konsole auswählen.'
        'msg.already'          = 'Es besteht bereits eine Verbindung. Zum Wechseln zuerst trennen.'
        'msg.connecting'       = 'Verbinde mit {0} ...'
        'msg.disconnecting'    = 'Trenne Verbindung ...'
        'msg.notconnected'     = 'Es besteht keine aktive Verbindung.'
        'msg.disconnected'     = 'Verbindung getrennt.'
        'msg.tunnelup'         = 'Tunnel steht.'
        'msg.reconnecting'     = 'Verbindung verloren - baue neu auf ({0}/5) ...'
        'msg.unstable'         = 'Verbindung instabil - automatische Versuche gestoppt.'
        'msg.timeout'          = 'Zeitüberschreitung (Zustand: {0}).'
        'msg.password'         = 'Die Konsole ist passwortgeschützt. Einmalig in der offiziellen GUI entsperren.'
        'msg.error'            = 'Fehler: {0}'
        'msg.taskfail'         = 'Aufgabe fehlgeschlagen: {0}'
        'msg.lang'             = 'Sprache: {0}'
        'msg.servicefail'      = 'Dienst nicht erreichbar: {0}'
        'doctor.title'         = 'SELBSTTEST'
        'doctor.service'       = 'Windows-Dienst'
        'doctor.notfound'      = 'nicht gefunden'
        'doctor.gui'           = 'GUI-PROZESS'
        'doctor.gui.running'   = 'läuft ({0})'
        'doctor.gui.hint'      = 'Hinweis: Die GUI verursacht die periodischen Netzwerkabfragen.'
        'doctor.gui.stopped'   = 'läuft nicht (reiner VPN-Betrieb)'
        'doctor.consoles'      = 'Konsolen'
        'doctor.probe.fail'    = 'Fehler nach {0:N0} ms'
        'ok'                   = '[ OK ]'
        'prompt'               = '>'
    }
    en = @{
        'app.title'            = 'WiFiAlphaMan // VPN-ONLY'
        'banner.sub'           = '// TELEPORT VPN CONTROL'
        'credit'               = 'BY WWW.RAEBIGER.PRO'
        'title.tagline'        = 'MAKE VPN ALPHA AGAIN'
        'lang'                 = 'LANG'
        'list.title'           = 'TELEPORT CONSOLES'
        'list.count'           = '[ {0} ]'
        'col.idx'              = '#'
        'col.name'             = 'NAME'
        'col.model'            = 'MODEL'
        'col.ip'               = 'IP'
        'col.source'           = 'SOURCE'
        'btn.refresh'          = '[ REFRESH ]'
        'btn.connect'          = '[ CONNECT ]'
        'btn.disconnect'       = '[ DISCONNECT ]'
        'btn.selftest'         = '[ SELF-TEST ]'
        'btn.close'            = '[ CLOSE ]'
        'state.label'          = 'STATE'
        'state.established'    = 'CONNECTED'
        'state.connecting'     = 'CONNECTING ...'
        'state.disconnecting'  = 'DISCONNECTING ...'
        'state.void'           = 'DISCONNECTED'
        'state.unknown'        = 'UNKNOWN'
        'daemon.label'         = 'DAEMON'
        'daemon.online'        = 'ONLINE @ {0}'
        'daemon.offline'       = 'UNREACHABLE @ {0}'
        'traffic.label'        = 'TOTAL'
        'traffic.value'        = '{0:N2} GB DOWN  |  {1:N2} GB UP'
        'live.label'           = 'LIVE'
        'live.value'           = '{0:N1} Mbps DOWN  |  {1:N1} Mbps UP'
        'source.invitation'    = 'INVITATION'
        'source.sso'           = 'SSO'
        'source.local'         = 'LOCAL'
        'msg.ready'            = 'Ready.'
        'msg.loading'          = 'Loading consoles ...'
        'msg.loaded'           = '{0} console(s) loaded.'
        'msg.none'             = 'No Teleport consoles known. Add an invitation once via the official GUI.'
        'msg.select'           = 'Select a console first.'
        'msg.already'          = 'A connection is already active. Disconnect before switching.'
        'msg.connecting'       = 'Connecting to {0} ...'
        'msg.disconnecting'    = 'Disconnecting ...'
        'msg.notconnected'     = 'No active connection.'
        'msg.disconnected'     = 'Connection closed.'
        'msg.tunnelup'         = 'Tunnel established.'
        'msg.reconnecting'     = 'Connection lost - reconnecting ({0}/5) ...'
        'msg.unstable'         = 'Connection unstable - automatic retries stopped.'
        'msg.timeout'          = 'Timeout (state: {0}).'
        'msg.password'         = 'This console is password protected. Unlock it once in the official GUI.'
        'msg.error'            = 'Error: {0}'
        'msg.taskfail'         = 'Task failed: {0}'
        'msg.lang'             = 'Language: {0}'
        'msg.servicefail'      = 'Daemon unreachable: {0}'
        'doctor.title'         = 'SELF-TEST'
        'doctor.service'       = 'Windows service'
        'doctor.notfound'      = 'not found'
        'doctor.gui'           = 'GUI PROCESS'
        'doctor.gui.running'   = 'running ({0})'
        'doctor.gui.hint'      = 'Note: the GUI causes the periodic network polling.'
        'doctor.gui.stopped'   = 'not running (VPN-only mode)'
        'doctor.consoles'      = 'Consoles'
        'doctor.probe.fail'    = 'failed after {0:N0} ms'
        'ok'                   = '[ OK ]'
        'prompt'               = '>'
    }
}

function Resolve-Language {
    param([string]$Requested)
    if ($Requested -in @('de', 'en')) { return $Requested }
    $ui = [System.Globalization.CultureInfo]::CurrentUICulture
    $two = $ui.TwoLetterISOLanguageName
    if ($two -eq 'en') { return 'en' }
    return 'de'
}

$script:language = Resolve-Language $Language

function T {
    param([string]$Key, [object[]]$Arguments = @())
    $table = $script:strings[$script:language]
    $template = if ($table.ContainsKey($Key)) { $table[$Key] } else { $script:strings['de'][$Key] }
    if (-not $template) { return $Key }
    if ($Arguments.Count -gt 0) { return ($template -f $Arguments) }
    return $template
}

# ---------------------------------------------------------------- Daemon-API

function Invoke-Api {
    param(
        [ValidateSet('GET', 'POST')][string]$Method,
        [string]$Path,
        [object]$Body
    )

    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        try {
            if ($Method -eq 'GET' -and $null -eq $Body) {
                $http = [System.Net.HttpWebRequest]::Create("$script:ApiBase/$Path")
                $http.Timeout = 5000
                $http.ReadWriteTimeout = 5000
                foreach ($headerName in $script:Headers.Keys) {
                    $http.Headers[$headerName] = $script:Headers[$headerName]
                }
                $webResponse = $http.GetResponse()
                $contentText = (New-Object System.IO.StreamReader($webResponse.GetResponseStream(), [System.Text.Encoding]::UTF8)).ReadToEnd()
                $webResponse.Close()
            } else {
                $request = @{
                    Uri             = "$script:ApiBase/$Path"
                    Method          = $Method
                    Headers         = $script:Headers
                    TimeoutSec      = 15
                    UseBasicParsing = $true
                }
                if ($null -ne $Body) {
                    $request.Headers = $script:Headers.Clone()
                    $request.Headers['Content-Type'] = 'application/json'
                    $request.Body = ($Body | ConvertTo-Json -Compress -Depth 8)
                }
                $response = Invoke-WebRequest @request
                $contentText = $null
                try {
                    if ($response.RawContentStream) {
                        $stream = $response.RawContentStream
                        $stream.Position = 0
                        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8, $true)
                        $contentText = $reader.ReadToEnd()
                        $reader.Dispose()
                    }
                } catch {
                    $contentText = $null
                }
                if ([string]::IsNullOrEmpty($contentText)) { $contentText = [string]$response.Content }
            }

            if ([string]::IsNullOrWhiteSpace($contentText)) { return $null }
            return $contentText | ConvertFrom-Json
        } catch {
            $detail = $_.Exception.Message
            if ($_.Exception.InnerException) { $detail = $_.Exception.InnerException.Message }
            $status = $null
            try { $status = $_.Exception.Response.StatusCode.value__ } catch { }
            if ($attempt -eq 0 -and ($status -eq 401 -or $detail -match 'unauthorized|401')) {
                $null = Update-DaemonAuth
                continue
            }
            throw "Dienst nicht erreichbar ($Method /$Path): $detail"
        }
    }
}

$connectBody = @'
param($baseUrl, $secret, $timeoutSeconds, $token)
$headers = @{ 'X-WiFiman-Client' = '1'; 'Content-Type' = 'application/json' }
try {
    $freshPipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', 'wifiman-desktop', [System.IO.Pipes.PipeDirection]::InOut)
    $freshConnect = $freshPipe.ConnectAsync(700)
    if (-not $freshConnect.Wait(900)) { throw 'pipe busy' }
    $freshBuffer = New-Object byte[] 4096
    $freshTask = $freshPipe.ReadAsync($freshBuffer, 0, $freshBuffer.Length)
    if ($freshTask.Wait(700) -and $freshTask.Result -gt 0) {
        $freshToken = ([System.Text.Encoding]::UTF8.GetString($freshBuffer, 0, $freshTask.Result)).Trim([char]0, [char]13, [char]10, ' ')
        if ($freshToken) { $token = $freshToken }
    }
    $freshPipe.Dispose()
} catch {
}
if ($token) { $headers['Authorization'] = "Bearer $token" }
try {
    $payload = @{ InvitationSecret = $secret } | ConvertTo-Json -Compress
    $null = Invoke-WebRequest -Uri "$baseUrl/teleport/on" -Method Post -Headers $headers -Body $payload -TimeoutSec 120 -UseBasicParsing
    $deadline = (Get-Date).AddSeconds($timeoutSeconds)
    $state = ''
    while ((Get-Date) -lt $deadline) {
        $status = Invoke-RestMethod -Uri "$baseUrl/teleport/connection/status" -Headers $headers -TimeoutSec 10
        $state = $status.state
        if ($state -eq 'connection.state.established') {
            return [pscustomobject]@{ Ok = $true; State = $state; Code = 'ok'; Detail = '' }
        }
        Start-Sleep -Milliseconds 500
    }
    return [pscustomobject]@{ Ok = $false; State = $state; Code = 'timeout'; Detail = $state }
} catch {
    $message = $_.Exception.Message
    if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $message = $_.ErrorDetails.Message }
    if ($message -match 'secretMissingPassword') {
        return [pscustomobject]@{ Ok = $false; State = ''; Code = 'password'; Detail = '' }
    }
    return [pscustomobject]@{ Ok = $false; State = ''; Code = 'error'; Detail = $message }
}
'@

$disconnectBody = @'
param($baseUrl, $token)
$headers = @{ 'X-WiFiman-Client' = '1'; 'Content-Type' = 'application/json' }
try {
    $freshPipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', 'wifiman-desktop', [System.IO.Pipes.PipeDirection]::InOut)
    $freshConnect = $freshPipe.ConnectAsync(700)
    if (-not $freshConnect.Wait(900)) { throw 'pipe busy' }
    $freshBuffer = New-Object byte[] 4096
    $freshTask = $freshPipe.ReadAsync($freshBuffer, 0, $freshBuffer.Length)
    if ($freshTask.Wait(700) -and $freshTask.Result -gt 0) {
        $freshToken = ([System.Text.Encoding]::UTF8.GetString($freshBuffer, 0, $freshTask.Result)).Trim([char]0, [char]13, [char]10, ' ')
        if ($freshToken) { $token = $freshToken }
    }
    $freshPipe.Dispose()
} catch {
}
if ($token) { $headers['Authorization'] = "Bearer $token" }
try {
    $null = Invoke-WebRequest -Uri "$baseUrl/teleport/off" -Method Post -Headers $headers -Body '{}' -TimeoutSec 60 -UseBasicParsing
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $status = Invoke-RestMethod -Uri "$baseUrl/teleport/connection/status" -Headers $headers -TimeoutSec 10
        if ($status.state -eq 'connection.state.void') {
            return [pscustomobject]@{ Ok = $true; State = $status.state; Code = 'ok'; Detail = '' }
        }
        Start-Sleep -Milliseconds 500
    }
    return [pscustomobject]@{ Ok = $true; State = ''; Code = 'ok'; Detail = '' }
} catch {
    $message = $_.Exception.Message
    if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $message = $_.ErrorDetails.Message }
    return [pscustomobject]@{ Ok = $false; State = ''; Code = 'error'; Detail = $message }
}
'@

# Die Original-GUI hält dauerhaft eine WebSocket-Verbindung zu /ws. Ohne diese
# hält der Dienst die App für beendet und setzt den Teleport-Status zurück,
# obwohl der WireGuard-Tunnel weiterläuft. Darum halten wir die Verbindung offen.
$wsBody = @'
param($uri)
$buffer = New-Object byte[] 8192
while ($true) {
    $socket = $null
    try {
        $wsToken = [string]$env:WIFIMAN_API_TOKEN
        try {
            if ($wsToken) { throw 'env token' }
            $wsPipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', 'wifiman-desktop', [System.IO.Pipes.PipeDirection]::InOut)
            $wsPipe.Connect(1200)
            $wsBuffer = New-Object byte[] 4096
            $wsRead = $wsPipe.Read($wsBuffer, 0, $wsBuffer.Length)
            $wsPipe.Dispose()
            if ($wsRead -gt 0) {
                $wsToken = ([System.Text.Encoding]::UTF8.GetString($wsBuffer, 0, $wsRead)).Trim()
            }
        } catch {
        }
        $socket = [System.Net.WebSockets.ClientWebSocket]::new()
        if ($wsToken) {
            try { $socket.Options.SetRequestHeader('Authorization', "Bearer $wsToken") } catch { }
        }
        $socket.ConnectAsync([Uri]$uri, [Threading.CancellationToken]::None).Wait(5000) | Out-Null
        while ($socket.State -eq [System.Net.WebSockets.WebSocketState]::Open) {
            $segment = New-Object System.ArraySegment[byte] -ArgumentList (,$buffer)
            $cts = New-Object Threading.CancellationTokenSource(5000)
            try {
                $result = $socket.ReceiveAsync($segment, $cts.Token).Result
            } catch {
                continue
            } finally {
                $cts.Dispose()
            }
            if ($result -and $result.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) { break }
        }
    } catch {
    } finally {
        if ($socket) { try { $socket.Dispose() } catch { } }
    }
    Start-Sleep -Seconds 3
}
'@

$script:wsTask = $null
$script:presencePid = 0
function Start-AppPresenceShim {
    # Der Dienst (Version 1.1.3) beendet den Teleport-Tunnel nach ~6 s, wenn
    # er keinen Prozess namens "WiFiman Desktop" findet (util.WindowsAppRunningCheck).
    # Ein winziger, unsichtbarer Warteprozess mit genau diesem Namen hält die
    # Verbindung stabil, ohne die schwere Desktop-GUI zu starten.
    try {
        # Läuft das Tool selbst schon als 'WiFiman Desktop' (Start über die .cmd),
        # ist kein zusätzlicher Prozess nötig.
        # 1.3.0 prueft den Prozess 'wifiman-desktop.exe' - die App selbst laeuft darunter.
        if ($script:authToken) { return }
        if ((Get-Process -Id $PID).ProcessName -in @('WiFiman Desktop', 'wifiman-desktop')) { return }
        if (@(Get-Process -Name 'WiFiman Desktop', 'wifiman-desktop' -ErrorAction SilentlyContinue).Count -gt 0) { return }
        $shim = Join-Path $script:scriptDir 'WiFiman Desktop.exe'
        if (-not (Test-Path -LiteralPath $shim)) {
            $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
            Copy-Item -LiteralPath $psExe -Destination $shim -Force
        }
        $process = Start-Process -FilePath $shim -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 86400' -WindowStyle Hidden -PassThru
        $script:presencePid = $process.Id
    } catch {
    }
}

function Start-KeepAliveWebSocket {
    if ($script:wsTask) { return }
    try {
        $shell = [powershell]::Create()
        $null = $shell.AddScript($wsBody).AddParameter('uri', "ws://127.0.0.1:$Port/ws")
        $script:wsTask = [pscustomobject]@{ Shell = $shell; Handle = $shell.BeginInvoke() }
    } catch {
    }
}

# ---------------------------------------------------------------- Darstellung

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WiFiAlphaMan // VPN-ONLY" Height="660" Width="1000"
        MinHeight="560" MinWidth="880"
        WindowStyle="None" ResizeMode="CanResize"
        WindowStartupLocation="CenterScreen"
        KeyboardNavigation.TabNavigation="Cycle"
        Background="#070B09" Foreground="#B9F6CE"
        FontSize="13">
  <Window.Resources>
    <SolidColorBrush x:Key="Accent" Color="#39FF88"/>
    <SolidColorBrush x:Key="Muted" Color="#6FA98A"/>
    <SolidColorBrush x:Key="Panel" Color="#0C1310"/>
    <SolidColorBrush x:Key="Border" Color="#1E3A2C"/>
    <SolidColorBrush x:Key="Text" Color="#B9F6CE"/>

    <Style x:Key="CmdButton" TargetType="Button">
      <Setter Property="Background" Value="#0F1713"/>
      <Setter Property="Foreground" Value="#B9F6CE"/>
      <Setter Property="BorderBrush" Value="#2A5B41"/>
      <Setter Property="Padding" Value="14,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1"
                    CornerRadius="2" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#16281E"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="#39FF88"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#1E3A2A"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="#39FF88"/>
                <Setter TargetName="Bd" Property="BorderThickness" Value="2"/>
                <Setter TargetName="Bd" Property="Effect">
                  <Setter.Value>
                    <DropShadowEffect Color="#39FF88" BlurRadius="12" ShadowDepth="0" Opacity="0.85"/>
                  </Setter.Value>
                </Setter>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#1E3A2A"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="AccentButton" TargetType="Button" BasedOn="{StaticResource CmdButton}">
      <Setter Property="Background" Value="#123A22"/>
      <Setter Property="BorderBrush" Value="#39FF88"/>
      <Setter Property="Foreground" Value="#39FF88"/>
      <Setter Property="FontWeight" Value="Bold"/>
    </Style>

    <Style x:Key="HackerItem" TargetType="ListViewItem">
      <Setter Property="Foreground" Value="#A9B4AE"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Padding" Value="2,3"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListViewItem">
            <Border x:Name="Bd" Background="{TemplateBinding Background}"
                    Padding="{TemplateBinding Padding}" SnapsToDevicePixels="True"
                    BorderBrush="Transparent" BorderThickness="1">
              <GridViewRowPresenter Content="{TemplateBinding Content}"
                                    Columns="{TemplateBinding GridView.ColumnCollection}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#102018"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#173326"/>
                <Setter Property="Foreground" Value="#D7E3DB"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter TargetName="Bd" Property="BorderBrush" Value="#39FF88"/>
              </Trigger>
              <DataTrigger Binding="{Binding Connected}" Value="True">
                <Setter Property="Foreground" Value="#39FF88"/>
                <Setter Property="FontWeight" Value="Bold"/>
                <Setter TargetName="Bd" Property="Background" Value="#0F2418"/>
              </DataTrigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="GridViewColumnHeader">
      <Setter Property="Background" Value="#0C1310"/>
      <Setter Property="Foreground" Value="#6FA98A"/>
      <Setter Property="BorderBrush" Value="#1E3A2C"/>
      <Setter Property="BorderThickness" Value="0,0,1,1"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="GridViewColumnHeader">
            <Border Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="HackerCombo" TargetType="ComboBox">
      <Setter Property="Foreground" Value="#B9F6CE"/>
      <Setter Property="Background" Value="#0F1713"/>
      <Setter Property="BorderBrush" Value="#2A5B41"/>
      <Setter Property="Height" Value="26"/>
      <Setter Property="Width" Value="112"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <Border Background="{TemplateBinding Background}"
                      BorderBrush="{TemplateBinding BorderBrush}"
                      BorderThickness="1" CornerRadius="2"/>
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="18"/>
                </Grid.ColumnDefinitions>
                <ContentPresenter Grid.Column="0" Margin="8,0,0,0" VerticalAlignment="Center"
                                  Content="{TemplateBinding SelectionBoxItem}"
                                  ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"/>
                <Path Grid.Column="1" Data="M0,0 L4,4 L8,0" Stroke="#39FF88" StrokeThickness="1.4"
                      HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Grid>
              <ToggleButton Focusable="False" Background="Transparent" BorderThickness="0"
                            IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border Background="Transparent"/>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <Popup x:Name="PART_Popup" IsOpen="{TemplateBinding IsDropDownOpen}"
                     Placement="Bottom" AllowsTransparency="True" Focusable="False">
                <Border Background="#0B120E" BorderBrush="#39FF88" BorderThickness="1"
                        MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
                  <StackPanel IsItemsHost="True"/>
                </Border>
              </Popup>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter Property="BorderBrush" Value="#39FF88"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="#B9F6CE"/>
      <Setter Property="Padding" Value="8,4"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBoxItem">
            <Border x:Name="Bd" Background="Transparent" Padding="{TemplateBinding Padding}">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsHighlighted" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#173326"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter Property="Foreground" Value="#39FF88"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="14"/>
      <Setter Property="Background" Value="#0B120E"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Width="14" Background="{TemplateBinding Background}">
              <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
                <RowDefinition Height="Auto"/>
              </Grid.RowDefinitions>
              <RepeatButton Grid.Row="0" Height="14" Focusable="False" Background="Transparent"
                            BorderThickness="0" Command="ScrollBar.LineUpCommand">
                <TextBlock Text="▲" Foreground="#39FF88" FontSize="8" HorizontalAlignment="Center"/>
              </RepeatButton>
              <Track Grid.Row="1" x:Name="PART_Track" Orientation="Vertical" IsDirectionReversed="True">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False" BorderThickness="0"/>
                </Track.DecreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Width="10" Background="#133D26" BorderBrush="#39FF88" BorderThickness="1"/>
                </Track.Thumb>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False" BorderThickness="0"/>
                </Track.IncreaseRepeatButton>
              </Track>
              <RepeatButton Grid.Row="2" Height="14" Focusable="False" Background="Transparent"
                            BorderThickness="0" Command="ScrollBar.LineDownCommand">
                <TextBlock Text="▼" Foreground="#39FF88" FontSize="8" HorizontalAlignment="Center"/>
              </RepeatButton>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="34"/>
      <RowDefinition Height="*"/>
    </Grid.RowDefinitions>

    <Border x:Name="titleBar" Grid.Row="0" Background="#0B120E"
            BorderBrush="#1E3A2C" BorderThickness="0,0,0,1">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="10,0,0,0">
          <TextBlock Text="▌" Foreground="#39FF88" FontSize="14" VerticalAlignment="Center"/>
          <TextBlock Text="WiFiAlphaMan" Foreground="#39FF88" FontSize="12" FontWeight="Bold"
                     VerticalAlignment="Center" Margin="6,0,0,0"/>
          <TextBlock Text=" :: " Foreground="#6FA98A" FontSize="11" VerticalAlignment="Center"/>
          <TextBlock x:Name="txtTitleTag" Foreground="#6FA98A" FontSize="11" VerticalAlignment="Center"/>
        </StackPanel>
        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,6,0">
          <Button x:Name="btnMin" Style="{StaticResource CmdButton}" Content="_" Padding="10,1" Margin="0,0,4,0" FontSize="12"/>
          <Button x:Name="btnMax" Style="{StaticResource CmdButton}" Content="□" Padding="10,1" Margin="0,0,4,0" FontSize="12"/>
          <Button x:Name="btnCloseWin" Style="{StaticResource CmdButton}" Content="X" Padding="10,1" FontSize="12"/>
        </StackPanel>
      </Grid>
    </Border>

    <Grid Grid.Row="1" Margin="16">
      <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <Grid Grid.Row="0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Grid.Column="0">
        <TextBlock x:Name="txtBanner" FontSize="9.5" LineHeight="10.5" Foreground="#39FF88"
                   TextWrapping="NoWrap" xml:space="preserve">██╗    ██╗ ██╗ ███████╗ ██╗  █████╗  ██╗      ██████╗  ██╗  ██╗  █████╗  ███╗   ███╗  █████╗  ███╗   ██╗
██║    ██║ ██║ ██╔════╝ ██║ ██╔══██╗ ██║      ██╔══██╗ ██║  ██║ ██╔══██╗ ████╗ ████║ ██╔══██╗ ████╗  ██║
██║ █╗ ██║ ██║ █████╗   ██║ ███████║ ██║      ██████╔╝ ███████║ ███████║ ██╔████╔██║ ███████║ ██╔██╗ ██║
██║███╗██║ ██║ ██╔══╝   ██║ ██╔══██║ ██║      ██╔═══╝  ██╔══██║ ██╔══██║ ██║╚██╔╝██║ ██╔══██║ ██║╚██╗██║
╚███╔███╔╝ ██║ ██║      ██║ ██║  ██║ ███████╗ ██║      ██║  ██║ ██║  ██║ ██║ ╚═╝ ██║ ██║  ██║ ██║ ╚████║
 ╚══╝╚══╝  ╚═╝ ╚═╝      ╚═╝ ╚═╝  ╚═╝ ╚══════╝ ╚═╝      ╚═╝  ╚═╝ ╚═╝  ╚═╝ ╚═╝     ╚═╝ ╚═╝  ╚═╝ ╚═╝  ╚═══╝</TextBlock>
        <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
          <TextBlock x:Name="txtSubtitle" FontSize="11" Foreground="#6FA98A"/>
          <TextBlock x:Name="txtCredit" FontSize="11" Foreground="#39FF88" Margin="16,0,0,0"/>
        </StackPanel>
      </StackPanel>
      <StackPanel Grid.Column="1" VerticalAlignment="Top">
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
          <TextBlock x:Name="lblLang" FontSize="11" Foreground="#6FA98A" VerticalAlignment="Center" Margin="0,0,8,0"/>
          <ComboBox x:Name="cmbLanguage" Style="{StaticResource HackerCombo}" TabIndex="10"/>
        </StackPanel>
        <TextBlock x:Name="txtVersion" Text="v0.45" HorizontalAlignment="Right"
                   FontSize="11" Foreground="#6FA98A" Margin="0,4,2,0"/>
        <TextBlock x:Name="txtClock" HorizontalAlignment="Right"
                   FontSize="11" Foreground="#6FA98A" Margin="0,2,2,0"/>
      </StackPanel>
    </Grid>

    <Border Grid.Row="1" Background="#0C1310" BorderBrush="#1E3A2C" BorderThickness="1"
            CornerRadius="2" Padding="12,8" Margin="0,12,0,0">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <StackPanel Grid.Column="0">
          <TextBlock x:Name="txtStateLine" FontSize="13" FontWeight="Bold"/>
          <TextBlock x:Name="txtServiceLine" FontSize="12" Foreground="#6FA98A" Margin="0,3,0,0"/>
          <TextBlock x:Name="txtTrafficLine" FontSize="12" Foreground="#6FA98A" Margin="0,3,0,0"/>
          <TextBlock x:Name="txtLiveLine" FontSize="12" Foreground="#6FA98A" Margin="0,3,0,0"/>
        </StackPanel>
        <StackPanel Grid.Column="1" VerticalAlignment="Top" HorizontalAlignment="Right">
          <Grid x:Name="tunGrid" Margin="0,6,0,0" HorizontalAlignment="Right" Visibility="Collapsed">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/>
            </Grid.RowDefinitions>
            <TextBlock Grid.Row="0" Grid.Column="0" Text="IPv4" FontSize="12" Foreground="#6FA98A"/>
            <TextBlock Grid.Row="0" Grid.Column="1" x:Name="txtTunIp" FontSize="12" Foreground="#6FA98A" Margin="14,0,0,0"/>
            <TextBlock Grid.Row="1" Grid.Column="0" Text="IPv6" FontSize="12" Foreground="#6FA98A" Margin="0,2,0,0"/>
            <TextBlock Grid.Row="1" Grid.Column="1" x:Name="txtTunIp6" FontSize="12" Foreground="#6FA98A" Margin="14,2,0,0"/>
            <TextBlock Grid.Row="2" Grid.Column="0" Text="GATEWAY" FontSize="12" Foreground="#6FA98A" Margin="0,2,0,0"/>
            <TextBlock Grid.Row="2" Grid.Column="1" x:Name="txtTunGw" FontSize="12" Foreground="#6FA98A" Margin="14,2,0,0"/>
            <TextBlock Grid.Row="3" Grid.Column="0" Text="DNS" FontSize="12" Foreground="#6FA98A" Margin="0,2,0,0"/>
            <TextBlock Grid.Row="3" Grid.Column="1" x:Name="txtTunDns" FontSize="12" Foreground="#6FA98A" Margin="14,2,0,0"/>
          </Grid>
        </StackPanel>
      </Grid>
    </Border>

    <Border Grid.Row="2" Background="#0C1310" BorderBrush="#1E3A2C" BorderThickness="1"
            CornerRadius="2" Margin="0,12,0,0">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Grid Grid.Row="0" Margin="12,8,12,6">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Grid.Column="0" Orientation="Horizontal">
            <TextBlock x:Name="txtListTitle" Foreground="#39FF88" FontWeight="Bold" FontSize="12"/>
            <TextBlock x:Name="txtGameQuote" Foreground="#6FA98A" FontSize="12" Margin="8,0,0,0"/>
          </StackPanel>
          <TextBlock x:Name="txtListCount" Grid.Column="1" Foreground="#6FA98A" FontSize="12"/>
        </Grid>
        <ListView x:Name="lstConsoles" Grid.Row="1" TabIndex="0" Margin="6,0,6,6" BorderThickness="0"
                  Background="Transparent" Foreground="#B9F6CE"
                  Focusable="True" IsTabStop="True"
                  KeyboardNavigation.TabNavigation="Once"
                  KeyboardNavigation.DirectionalNavigation="Contained"
                  ItemContainerStyle="{StaticResource HackerItem}"
                  ScrollViewer.HorizontalScrollBarVisibility="Auto">
          <ListView.View>
            <GridView AllowsColumnReorder="False">
              <GridViewColumn Header="#" Width="48" DisplayMemberBinding="{Binding Index}"/>
              <GridViewColumn Header="NAME" Width="290" DisplayMemberBinding="{Binding Name}"/>
              <GridViewColumn Header="MODELL" Width="210" DisplayMemberBinding="{Binding Model}"/>
              <GridViewColumn Header="IP" Width="145" DisplayMemberBinding="{Binding Ip}"/>
              <GridViewColumn Header="QUELLE" Width="150" DisplayMemberBinding="{Binding Source}"/>
            </GridView>
          </ListView.View>
        </ListView>
      </Grid>
    </Border>

    <Grid Grid.Row="3" Margin="0,12,0,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <Button x:Name="btnRefresh" Grid.Column="0" TabIndex="1" Style="{StaticResource CmdButton}" Margin="0,0,8,0"/>
      <Button x:Name="btnConnect" Grid.Column="1" TabIndex="2" Style="{StaticResource AccentButton}" Margin="0,0,8,0"/>
      <Button x:Name="btnDisconnect" Grid.Column="2" TabIndex="3" Style="{StaticResource CmdButton}" Margin="0,0,8,0"/>
      <ProgressBar x:Name="prgBusy" Grid.Column="3" Height="4" VerticalAlignment="Center"
                   IsIndeterminate="True" Visibility="Collapsed" Margin="10,0,10,0"
                   Foreground="#39FF88" Background="#0F1713" BorderThickness="0"/>
      <Button x:Name="btnDoctor" Grid.Column="4" TabIndex="4" Style="{StaticResource CmdButton}" Margin="0,0,8,0"/>
      <Button x:Name="btnClose" Grid.Column="5" TabIndex="5" Style="{StaticResource CmdButton}"/>
    </Grid>

    <StackPanel Grid.Row="4" Orientation="Horizontal" Margin="2,10,2,0">
      <TextBlock x:Name="lblPrompt" Foreground="#39FF88" FontWeight="Bold" Margin="0,0,6,0"/>
      <TextBlock x:Name="txtMessage" Foreground="#6FA98A" TextWrapping="Wrap" VerticalAlignment="Center"/>
      <TextBlock x:Name="txtCursor" Foreground="#39FF88" Text="█" Margin="3,0,0,0" VerticalAlignment="Center"/>
    </StackPanel>
    </Grid>
  </Grid>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Parse($xaml)

# Eigene Titelleiste: Ziehen, Minimieren, Maximieren, Schließen.
$titleBar = $window.FindName('titleBar')
$btnMin = $window.FindName('btnMin')
$btnMax = $window.FindName('btnMax')
$btnCloseWin = $window.FindName('btnCloseWin')
$titleBar.Add_MouseLeftButtonDown({
    param($sender, $eventArgs)
    if ($eventArgs.ClickCount -eq 2) {
        Toggle-Maximize
        return
    }
    try { $window.DragMove() } catch { }
})
$script:pseudoMax = $false
$script:maxRestore = $null
function Toggle-Maximize {
    # WindowStyle=None hat kein WS_MAXIMIZEBOX; daher manuell auf die Arbeitsflaeche
    # vergroessern. WindowState bleibt Normal, damit DragMove weiter funktioniert.
    try {
        if ($script:pseudoMax -and $script:maxRestore) {
            $window.Left = $script:maxRestore.Left
            $window.Top = $script:maxRestore.Top
            $window.Width = $script:maxRestore.Width
            $window.Height = $script:maxRestore.Height
            $script:pseudoMax = $false
        } else {
            $script:maxRestore = @{
                Left = $window.Left; Top = $window.Top
                Width = $window.Width; Height = $window.Height
            }
            $area = [System.Windows.SystemParameters]::WorkArea
            $window.Left = $area.Left
            $window.Top = $area.Top
            $window.Width = $area.Width
            $window.Height = $area.Height
            $script:pseudoMax = $true
        }
    } catch {
    }
}

$btnMin.Add_Click({ $window.WindowState = 'Minimized' })
$btnMax.Add_Click({ Toggle-Maximize })
$btnCloseWin.Add_Click({ $window.Close() })

# Schriftwahl mit Fallback-Kette und Glyphen-Test: Das Banner braucht
# Block- und Rahmenzeichen (█ ╗ ╔ ═ ║ ╚ ╝). Consolas ist ab Windows Vista
# Bestandteil jedes Desktop-Windows; Cascadia Mono wird nur genutzt, wenn
# vorhanden und vollständig.
$mono = 'Consolas'
try {
    $installed = @([Windows.Media.Fonts]::SystemFontFamilies | ForEach-Object { $_.Source })
    $candidates = @('Cascadia Mono', 'Consolas', 'Lucida Console', 'Courier New', 'Segoe UI')
    $requiredGlyphs = @(0x2588, 0x2557, 0x2554, 0x2550, 0x2551, 0x255A, 0x255D)  # █ ╗ ╔ ═ ║ ╚ ╝
    foreach ($candidate in $candidates) {
        if ($installed -notcontains $candidate) { continue }
        try {
            $typeface = [Windows.Media.Typeface]::new([Windows.Media.FontFamily]::new($candidate))
            $glyphTypeface = $null
            if ($typeface.TryGetGlyphTypeface([ref]$glyphTypeface) -and $glyphTypeface) {
                $missing = @($requiredGlyphs | Where-Object { -not $glyphTypeface.CharacterToGlyphMap.ContainsKey($_) })
                if ($missing.Count -eq 0) {
                    $mono = $candidate
                    break
                }
            }
        } catch {
        }
    }
} catch {
}
$window.FontFamily = [Windows.Media.FontFamily]::new($mono)
$script:uiFont = $mono

$txtSubtitle = $window.FindName('txtSubtitle')
$lblLang = $window.FindName('lblLang')
$cmbLanguage = $window.FindName('cmbLanguage')
$txtVersion = $window.FindName('txtVersion')
$txtStateLine = $window.FindName('txtStateLine')
$txtServiceLine = $window.FindName('txtServiceLine')
$txtTrafficLine = $window.FindName('txtTrafficLine')
$txtLiveLine = $window.FindName('txtLiveLine')
$txtClock = $window.FindName('txtClock')
$txtTunIp = $window.FindName('txtTunIp')
$txtTunIp6 = $window.FindName('txtTunIp6')
$txtTunGw = $window.FindName('txtTunGw')
$txtTunDns = $window.FindName('txtTunDns')
$tunGrid = $window.FindName('tunGrid')
$txtTitleTag = $window.FindName('txtTitleTag')
$txtCredit = $window.FindName('txtCredit')

$txtCredit.Background = [System.Windows.Media.Brushes]::Transparent
$txtCredit.Cursor = [System.Windows.Input.Cursors]::Hand
$txtCredit.Add_MouseLeftButtonUp({
    try {
        [IO.File]::WriteAllText((Join-Path $script:scriptDir 'link.request'), 'https://www.raebiger.pro')
    } catch {
    }
})
$txtGameQuote = $window.FindName('txtGameQuote')

$txtListTitle = $window.FindName('txtListTitle')
$txtListCount = $window.FindName('txtListCount')
$lstConsoles = $window.FindName('lstConsoles')

# Spaltenklick sortiert die Liste (auf-/absteigend).
$lstConsoles.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
    param($sender, $eventArgs)
    $element = $eventArgs.OriginalSource
    while ($element -and -not ($element -is [System.Windows.Controls.GridViewColumnHeader])) {
        $element = [System.Windows.Media.VisualTreeHelper]::GetParent($element)
    }
    if (-not $element -or -not $element.Column) { return }
    $binding = $element.Column.DisplayMemberBinding
    if (-not $binding) { return }
    $key = $binding.Path.Path
    if ($script:sortKey -eq $key) {
        $script:sortDescending = -not $script:sortDescending
    } else {
        $script:sortKey = $key
        $script:sortDescending = $false
    }
    Render-Consoles
})
$btnRefresh = $window.FindName('btnRefresh')
$btnConnect = $window.FindName('btnConnect')
$btnDisconnect = $window.FindName('btnDisconnect')
$btnDoctor = $window.FindName('btnDoctor')
$btnClose = $window.FindName('btnClose')
$prgBusy = $window.FindName('prgBusy')
$txtMessage = $window.FindName('txtMessage')
$txtCursor = $window.FindName('txtCursor')
$lblPrompt = $window.FindName('lblPrompt')

$brushAccent = [Windows.Media.BrushConverter]::new().ConvertFromString('#39FF88')
$brushMuted = [Windows.Media.BrushConverter]::new().ConvertFromString('#6FA98A')
$brushText = [Windows.Media.BrushConverter]::new().ConvertFromString('#B9F6CE')
$brushError = [Windows.Media.BrushConverter]::new().ConvertFromString('#FF5F56')
$brushWarn = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFC857')
$brushDim = [Windows.Media.BrushConverter]::new().ConvertFromString('#446B55')

function Set-Message {
    param([string]$Key, [object[]]$Arguments = @(), [ValidateSet('info', 'ok', 'warn', 'error')][string]$Kind = 'info')
    $script:message = @{ Key = $Key; Arguments = $Arguments; Kind = $Kind; Raw = $null }
    Show-StoredMessage
}

function Set-MessageRaw {
    param([string]$Text, [ValidateSet('info', 'ok', 'warn', 'error')][string]$Kind = 'info')
    $script:message = @{ Key = $null; Arguments = @(); Kind = $Kind; Raw = $Text }
    Show-StoredMessage
}

function Show-StoredMessage {
    if (-not $script:message) { return }
    $text = if ($script:message.Raw) { $script:message.Raw } else { T $script:message.Key $script:message.Arguments }
    $txtMessage.Text = $text
    $color = switch ($script:message.Kind) {
        'ok' { $brushAccent }
        'warn' { $brushWarn }
        'error' { $brushError }
        default { $brushMuted }
    }
    $txtMessage.Foreground = $color
}

function Set-Busy {
    param([bool]$Busy)
    $script:busy = $Busy
    $prgBusy.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
    foreach ($button in @($btnRefresh, $btnConnect, $btnDoctor)) {
        $button.IsEnabled = -not $Busy
    }
    # Trennen bleibt immer klickbar, damit ein laufender Aufbau abgebrochen werden kann.
    $btnDisconnect.IsEnabled = $true
    if (-not $Busy) {
        $btnConnect.IsEnabled = $script:consoles.Count -gt 0
    }
}

function Convert-SourceLabel {
    param([string]$Source)
    if ([string]::IsNullOrWhiteSpace($Source)) { return '' }
    switch -Wildcard ($Source) {
        '*invitation*' { return T 'source.invitation' }
        '*sso*' { return T 'source.sso' }
        '*local*' { return T 'source.local' }
        default { return $Source.ToUpperInvariant() }
    }
}

function Get-SortLabel {
    param([string]$Key)
    # Ueber die Uebersetzungstabelle, damit die Spaltentitel der gewaehlten
    # Sprache folgen (vorher waren sie fest deutsch).
    switch ($Key) {
        'Index' { T 'col.idx' }
        'Name' { T 'col.name' }
        'Model' { T 'col.model' }
        'Ip' { T 'col.ip' }
        'Source' { T 'col.source' }
        default { T 'col.name' }
    }
}

function Update-SortHeaders {
    try {
        foreach ($column in $lstConsoles.View.Columns) {
            if (-not $column.DisplayMemberBinding) { continue }
            $path = $column.DisplayMemberBinding.Path.Path
            $text = Get-SortLabel $path
            if ($path -eq $script:sortKey) {
                $text += if ($script:sortDescending) { ' ▼' } else { ' ▲' }
            }
            $column.Header = $text
        }
    } catch {
    }
}

function Render-Consoles {
    $rows = @()
    $index = 0
    foreach ($console in $script:consoles) {
        $index++
        $rows += [pscustomobject]@{
            Index     = ('{0:00}' -f $index)
            Name      = $console.Name
            Model     = $console.Model
            Ip        = $console.Ip
            Source    = Convert-SourceLabel $console.RawSource
            Secret    = $console.Secret
            Connected = ($console.Secret -and $console.Secret -eq $script:connectedSecret)
        }
    }

    $sorted = if ($script:sortKey -eq 'Index') {
        @($rows | Sort-Object { [int]$_.Index })
    } else {
        @($rows | Sort-Object -Property $script:sortKey)
    }
    if ($script:sortDescending) { [array]::Reverse($sorted) }

    $selectedSecret = $null
    if ($lstConsoles.SelectedItem) { $selectedSecret = $lstConsoles.SelectedItem.Secret }

    $lstConsoles.ItemsSource = $sorted

    if ($selectedSecret) {
        $match = $sorted | Where-Object { $_.Secret -eq $selectedSecret } | Select-Object -First 1
        if ($match) { $lstConsoles.SelectedItem = $match }
    }
    if (-not $lstConsoles.SelectedItem -and $sorted.Count -gt 0) {
        $lstConsoles.SelectedIndex = 0
    }
    $txtListCount.Text = T 'list.count' @($sorted.Count)
    Update-SortHeaders
}

function Get-NetmaskFromPrefix {
    param([int]$Prefix)
    $parts = for ($i = 0; $i -lt 4; $i++) {
        $bits = [Math]::Max(0, [Math]::Min(8, $Prefix - 8 * $i))
        [int](256 - [Math]::Pow(2, 8 - $bits))
    }
    return ($parts -join '.')
}

$script:tunInfoCache = $null
$script:tunInfoStamp = [DateTime]::MinValue
$script:tunCachedState = ''

function Update-TunnelInfo {
    try {
        if ($script:state -ne 'connection.state.established') {
            $txtTunIp.Text = ''
            $txtTunIp6.Text = ''
            $txtTunGw.Text = ''
            $txtTunDns.Text = ''
            $tunGrid.Visibility = [Windows.Visibility]::Collapsed
            return
        }
        $tunStateChanged = ($script:tunCachedState -ne $script:state)
        if ($script:tunInfoCache -and -not $tunStateChanged) {
            $address = $script:tunInfoCache.Address
            $dns = $script:tunInfoCache.Dns
            $endpoint = $script:tunInfoCache.Endpoint
        } else {
            $address = ''
            $dns = ''
            $endpoint = ''
            # 1.3.0 nutzt einen Adapter "WireGuard Tunnel" mit wechselndem Namen
            # (wgwfm...); 1.1.3 nutzte utun. Adapterwerte sind unabhaengig davon.
            $adapter = $null
            try {
                $adapter = Get-NetAdapter -ErrorAction Stop | Where-Object {
                    $_.Status -eq 'Up' -and ($_.InterfaceDescription -eq 'WireGuard Tunnel' -or $_.Name -like 'wgwfm*' -or $_.Name -like 'utun*')
                } | Select-Object -First 1
            } catch {
            }
            if ($adapter) {
                try {
                    $ips = @(Get-NetIPAddress -InterfaceAlias $adapter.Name -ErrorAction Stop)
                    $v4 = $ips | Where-Object { $_.AddressFamily -eq 'IPv4' -and $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
                    $v6 = $ips | Where-Object { $_.AddressFamily -eq 'IPv6' -and $_.IPAddress -notlike 'fe80*' } | Select-Object -First 1
                    if ($v4) { $address = ('{0}/{1}' -f $v4.IPAddress, $v4.PrefixLength) }
                    if ($v6) { $address = (@($address, ('{0}/{1}' -f $v6.IPAddress, $v6.PrefixLength)) | Where-Object { $_ }) -join ', ' }
                } catch {
                }
                try {
                    $dnsValues = @(Get-DnsClientServerAddress -InterfaceAlias $adapter.Name -ErrorAction Stop |
                        Where-Object { $_.ServerAddresses.Count -gt 0 } |
                        ForEach-Object { $_.ServerAddresses })
                    if ($dnsValues.Count -gt 0) { $dns = (@($dnsValues) | Select-Object -Unique) -join ', ' }
                } catch {
                }
            }
            # Endpoint steht nur in der Konfiguration; Name variiert (utun.conf / wgwfm*.conf).
            try {
                $conf = Get-ChildItem -LiteralPath 'C:\Program Files\WiFiman Desktop' -Filter '*.conf' -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -eq 'utun.conf' -or $_.Name -like 'wgwfm*.conf' } |
                    Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if ($conf) {
                    foreach ($line in Get-Content -LiteralPath $conf.FullName -ErrorAction SilentlyContinue) {
                        if ($line -match '^\s*Endpoint\s*=\s*(.+)$') { $endpoint = $matches[1].Trim() }
                        if (-not $address -and $line -match '^\s*Address\s*=\s*(.+)$') { $address = $matches[1].Trim() }
                        if (-not $dns -and $line -match '^\s*DNS\s*=\s*(.+)$') { $dns = $matches[1].Trim() }
                    }
                }
            } catch {
            }
            $script:tunInfoCache = @{ Address = $address; Dns = $dns; Endpoint = $endpoint }
            $script:tunInfoStamp = Get-Date
            $script:tunCachedState = $script:state
        }
        $ipv4 = ''
        $ipv6 = ''
        foreach ($part in ($address -split ',')) {
            $value = $part.Trim()
            if (-not $value) { continue }
            if ($value -match ':' -and -not $ipv6) { $ipv6 = $value }
            elseif (-not $ipv4) { $ipv4 = $value }
        }
        if ($ipv4) {
            $prefix = 32
            $ipOnly = $ipv4
            if ($ipv4 -match '^(.+)/(\d+)$') { $ipOnly = $matches[1]; $prefix = [int]$matches[2] }
            $mask = Get-NetmaskFromPrefix -Prefix $prefix
            $txtTunIp.Text = ('{0}/{1} ({2})' -f $ipOnly, $prefix, $mask)
        } else {
            $txtTunIp.Text = '-'
        }
        $txtTunIp6.Text = if ($ipv6) { $ipv6 } else { '-' }
        $txtTunGw.Text = if ($endpoint) { $endpoint } else { '-' }
        $txtTunDns.Text = if ($dns) { $dns } else { '-' }
        $tunGrid.Visibility = [Windows.Visibility]::Visible
    } catch {
    }
}

$script:gameLevels = @(
    @{ Limit = 102400; Game = '0 BYTES. 0 GAINS'; Reference = ''; Comment = 'All Talk, no Traffic.' }
    @{ Limit = 5242880; Game = 'Wing Commander'; Reference = '5 MB'; Comment = 'Floppy Disk Energy.' }
    @{ Limit = 5767168; Game = 'DOOM'; Reference = '5,5 MB'; Comment = 'Yes, your VPN can run DOOM.' }
    @{ Limit = 15728640; Game = 'DOOM II'; Reference = '15 MB'; Comment = 'Hell has bandwidth.' }
    @{ Limit = 26214400; Game = 'Duke Nukem 3D'; Reference = '25 MB'; Comment = 'It''s time to kick ass and transfer bytes.' }
    @{ Limit = 83886080; Game = 'Quake'; Reference = '80 MB'; Comment = 'Quad Damage. Quad Traffic.' }
    @{ Limit = 419430400; Game = 'Half-Life'; Reference = '400 MB'; Comment = 'Half-Life 3 still not found.' }
    @{ Limit = 629145600; Game = 'Age of Empires II'; Reference = '600 MB'; Comment = 'Wololo! Your packets are mine.' }
    @{ Limit = 996147200; Game = 'Diablo II'; Reference = '950 MB'; Comment = 'Stay awhile and download.' }
    @{ Limit = 1610612736; Game = 'Battlefield 1942'; Reference = '1,5 GB'; Comment = 'Enemy bandwidth spotted.' }
    @{ Limit = 2362232013; Game = 'DOOM 3'; Reference = '2,2 GB'; Comment = 'Rip and transfer.' }
    @{ Limit = 5046586573; Game = 'GTA: San Andreas'; Reference = '4,7 GB'; Comment = 'Ah shit, here we download again.' }
    @{ Limit = 6442450944; Game = 'TES IV: Oblivion'; Reference = '6 GB'; Comment = 'Stop right there, bandwidth criminal!' }
    @{ Limit = 12884901888; Game = 'Crysis'; Reference = '12 GB'; Comment = 'But can your router run Crysis?' }
    @{ Limit = 17179869184; Game = 'GTA IV'; Reference = '16 GB'; Comment = 'Niko, let''s go downloading!' }
    @{ Limit = 21474836480; Game = 'Battlefield 3'; Reference = '20 GB'; Comment = 'Bandwidth superiority achieved.' }
    @{ Limit = 53687091200; Game = 'The Witcher 3'; Reference = '50 GB'; Comment = 'Toss a byte to your Witcher.' }
    @{ Limit = 75161927680; Game = 'Cyberpunk 2077'; Reference = '70 GB'; Comment = 'Wake the fuck up, Samurai.' }
    @{ Limit = 128849018880; Game = 'GTA V - Legacy'; Reference = '120 GB'; Comment = 'Wasted. Bandwidth, that is.' }
    @{ Limit = 161061273600; Game = 'Red Dead Redemption 2'; Reference = '150 GB'; Comment = 'I have a goddamn data plan, Arthur!' }
    @{ Limit = 236223201280; Game = 'GTA VI'; Reference = '220 GB'; Comment = 'Financially irresponsible bandwidth.' }
)

function Convert-SizeToBytes {
    param([string]$Text)
    if ($Text -match '^\s*([0-9]+(?:[.,][0-9]+)?)\s*(MB|GB)\s*$') {
        $value = [double]($matches[1].Replace(',', '.'))
        if ($matches[2] -eq 'GB') { return $value * 1GB }
        return $value * 1MB
    }
    return 0
}

function Get-TrafficLevel {
    param([double]$Bytes)
    for ($i = 0; $i -lt $script:gameLevels.Count; $i++) {
        if ($Bytes -lt $script:gameLevels[$i].Limit) {
            $levelIndex = if ($script:gameLevels[$i].Game -eq '0 BYTES. 0 GAINS') { 0 } else { $i }
            return [pscustomobject]@{
                Index     = $levelIndex
                Game      = $script:gameLevels[$i].Game
                Reference = $script:gameLevels[$i].Reference
                Comment   = $script:gameLevels[$i].Comment
            }
        }
    }
    $last = $script:gameLevels[$script:gameLevels.Count - 1]
    return [pscustomobject]@{ Index = $script:gameLevels.Count - 1; Game = $last.Game; Reference = $last.Reference; Comment = $last.Comment }
}

function Update-StatusUi {
    try {
        $status = Invoke-Api -Method GET -Path 'teleport/connection/status'
        $state = if ($status) { $status.state } else { '' }
        $labelKey = switch ($state) {
            'connection.state.established' { 'state.established' }
            'connection.state.connecting' { 'state.connecting' }
            'connection.state.disconnecting' { 'state.disconnecting' }
            'connection.state.void' { 'state.void' }
            default { 'state.unknown' }
        }
        $dot = if ($state -eq 'connection.state.established') { '[●]' } elseif ($state -eq 'connection.state.connecting' -or $state -eq 'connection.state.disconnecting') { '[~]' } else { '[ ]' }
        $uptimeText = ''
        if ($state -eq 'connection.state.established' -and $status.stateChangedAt) {
            try {
                $since = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$status.stateChangedAt).LocalDateTime
                $totalSeconds = [int][Math]::Max(0, ((Get-Date) - $since).TotalSeconds)
                $uptimeText = '  {0:00}:{1:00}:{2:00}' -f [int]($totalSeconds / 3600), [int](($totalSeconds % 3600) / 60), [int]($totalSeconds % 60)
            } catch {
            }
        }
        $txtStateLine.Text = ('{0} {1,-9}: {2}{3}' -f $dot, (T 'state.label'), (T $labelKey), $uptimeText)
        $txtStateLine.Foreground = if ($state -eq 'connection.state.established') { $brushAccent } else { $brushText }

        $txtServiceLine.Text = ('[+] {0,-9}: {1}' -f (T 'daemon.label'), (T 'daemon.online' @($script:ApiBase)))
        $txtServiceLine.Foreground = $brushMuted

        if ($status -and $status.statistics) {
            $rxBytes = [double]$status.statistics.rx
            $txBytes = [double]$status.statistics.tx
            $now = Get-Date
            $samples = $script:trafficSamples
            # Zähler-Reset (neue Verbindung) oder Sprung nach unten: Fenster leeren.
            if ($samples.Count -gt 0 -and $rxBytes -lt $samples[$samples.Count - 1].Rx) {
                $samples.Clear()
                $script:liveDownMbps = 0.0
                $script:liveUpMbps = 0.0
                $script:downHistory.Clear()
                $script:upHistory.Clear()
            }
            $samples.Add([pscustomobject]@{ T = $now; Rx = $rxBytes; Tx = $txBytes })
            # Nur die letzten 3 Sekunden betrachten, mindestens zwei Messpunkte behalten.
            while ($samples.Count -gt 2 -and ($now - $samples[0].T).TotalSeconds -gt 3) {
                $samples.RemoveAt(0)
            }
            if ($samples.Count -ge 2) {
                $oldest = $samples[0]
                $seconds = ($now - $oldest.T).TotalSeconds
                if ($seconds -ge 1.5) {
                    # Mittelwert über das Fenster: einzelne Doppel-/Null-Zuwächse
                    # des Daemon-Zählers verfälschen den Wert nicht mehr.
                    $windowDown = [Math]::Max(0, ($rxBytes - $oldest.Rx) * 8 / $seconds / 1e6)
                    $windowUp = [Math]::Max(0, ($txBytes - $oldest.Tx) * 8 / $seconds / 1e6)
                    # Median über die letzten drei Messungen entfernt einzelne Ausreißer.
                    $script:downHistory.Add($windowDown)
                    $script:upHistory.Add($windowUp)
                    while ($script:downHistory.Count -gt 3) { $script:downHistory.RemoveAt(0) }
                    while ($script:upHistory.Count -gt 3) { $script:upHistory.RemoveAt(0) }
                    $downSorted = @($script:downHistory | Sort-Object)
                    $upSorted = @($script:upHistory | Sort-Object)
                    $script:liveDownMbps = $downSorted[[int](($downSorted.Count - 1) / 2)]
                    $script:liveUpMbps = $upSorted[[int](($upSorted.Count - 1) / 2)]
                }
            }
            $level = Get-TrafficLevel -Bytes ($rxBytes + $txBytes)
            $referenceBytes = Convert-SizeToBytes $level.Reference
            if ($level.Index -eq 0 -or $referenceBytes -le 0) {
                $levelDisplay = 'L0: 0 BYTES. 0 GAINS'
                $levelLabel = 'Level 0'
            } else {
                $factor = ($rxBytes + $txBytes) / $referenceBytes
                $levelDisplay = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.0}x {1}, {2}', $factor, $level.Game, $level.Reference)
                $levelLabel = 'Level {0:00}' -f $level.Index
            }
            $totalText = ((T 'traffic.value') -f ($rxBytes / 1GB), ($txBytes / 1GB)) + ('  (' + $levelDisplay + ')')
            if ($state -eq 'connection.state.established') {
                $txtGameQuote.Text = ' :: ' + $levelLabel + ': ' + $level.Comment
            } else {
                $txtGameQuote.Text = ''
            }
            $liveText = (T 'live.value') -f $script:liveDownMbps, $script:liveUpMbps
            $txtTrafficLine.Text = ('[~] {0,-9}: {1}' -f (T 'traffic.label'), $totalText)
            $txtLiveLine.Text = ('[~] {0,-9}: {1}' -f (T 'live.label'), $liveText)
        } else {
            $script:trafficSamples.Clear()
            $script:liveDownMbps = 0.0
            $script:liveUpMbps = 0.0
            $script:downHistory.Clear()
            $script:upHistory.Clear()
            $txtTrafficLine.Text = ('[~] {0,-9}: -' -f (T 'traffic.label'))
            $txtLiveLine.Text = ('[~] {0,-9}: -' -f (T 'live.label'))
            $txtGameQuote.Text = ''
        }
        $txtTrafficLine.Foreground = $brushMuted
        $txtLiveLine.Foreground = $brushMuted
        $script:state = $state

        # Nur die tatsächlich verbundene Konsole grün markieren.
        $newConnected = ''
        if ($state -eq 'connection.state.established' -and $status.invitationSecret) {
            $newConnected = [string]$status.invitationSecret
        }
        if ($newConnected -ne $script:connectedSecret) {
            $script:connectedSecret = $newConnected
            Render-Consoles
        }
        if (-not $script:desiredSecret -and $newConnected -and -not $script:cancelConnect -and -not $script:userDisconnected) { $script:desiredSecret = $newConnected }

        # Automatisch neu verbinden: Der Dienst prüft den Tunnel per UDP-Echo und
        # schaltet ihn bei kurzen Timeouts ab. Die Original-GUI verbindet dann neu.
        # Wichtig: erst nach längerer stabiler Verbindung wird der Zähler genullt,
        # sonst entsteht eine Endlosschleife aus Aufbau und Abbau.
        if ($state -eq 'connection.state.established') {
            if ($script:connectedAt -eq [DateTime]::MinValue) { $script:connectedAt = Get-Date }
            if (((Get-Date) - $script:connectedAt).TotalSeconds -ge 30) {
                $script:autoReconnectAttempts = 0
                $script:nextReconnectAt = [DateTime]::MinValue
            }
        } else {
            $script:connectedAt = [DateTime]::MinValue
        }

        if ($script:desiredSecret -and -not $script:cancelConnect -and -not $script:userDisconnected -and
            $state -eq 'connection.state.void' -and
            -not $script:busy -and
            -not $script:reconnecting -and
            $script:autoReconnectAttempts -lt 5 -and
            (Get-Date) -ge $script:nextReconnectAt) {
            $script:reconnecting = $true
            $script:autoReconnectAttempts++
            $backoffSeconds = @(5, 10, 20, 40, 60)[$script:autoReconnectAttempts - 1]
            $script:nextReconnectAt = (Get-Date).AddSeconds($backoffSeconds)
            Set-Busy $true
            Set-Message 'msg.reconnecting' @($script:autoReconnectAttempts) 'warn'
            Start-Task -Kind 'connect' -Secret $script:desiredSecret
        }
        if ($script:desiredSecret -and $script:autoReconnectAttempts -ge 5 -and $state -eq 'connection.state.void') {
            $script:desiredSecret = ''
            Set-Message 'msg.unstable' @() 'error'
        }
    } catch {
        $detail = [string]$_.Exception.Message
        if ($detail -match '401|unauthorized|autorisiert' -and -not $script:authRefreshing) {
            $script:authRefreshing = $true
            try {
                if (Update-DaemonAuth) {
                    Update-ConsolesUi -ShowMessage $false
                }
            } catch {
            } finally {
                $script:authRefreshing = $false
            }
        }
        $txtStateLine.Text = ('[!] {0,-9}: {1}' -f (T 'state.label'), (T 'state.unknown'))
        $txtStateLine.Foreground = $brushError
        $txtServiceLine.Text = ('[!] {0,-9}: {1}' -f (T 'daemon.label'), (T 'daemon.offline' @($script:ApiBase)))
        $txtServiceLine.Foreground = $brushError
        $txtTrafficLine.Text = ('[~] {0,-9}: -' -f (T 'traffic.label'))
        $txtLiveLine.Text = ('[~] {0,-9}: -' -f (T 'live.label'))
        $txtTrafficLine.Foreground = $brushDim
        $txtLiveLine.Foreground = $brushDim
        $script:state = ''
    }
    Update-TunnelInfo
    $txtClock.Text = (Get-Date).ToString('HH:mm:ss')
}

function Update-ConsolesUi {
    param([bool]$ShowMessage = $true)
    if ($ShowMessage) { Set-Message 'msg.loading' }
    try {
        $raw = Invoke-Api -Method POST -Path 'teleport/connections' -Body @{
            InvitationSecrets = @()
            Local             = $false
        }
    } catch {
        Set-MessageRaw (T 'msg.servicefail' @($_.Exception.Message)) 'error'
        return
    }

    $consoles = @()
    foreach ($item in @($raw)) {
        if ($null -eq $item) { continue }
        $consoles += [pscustomobject]@{
            Name      = $item.name
            Model     = $item.model
            Ip        = $item.ip
            RawSource = $item.source
            Secret    = $item.invitationSecret
        }
    }
    $script:consoles = $consoles
    Render-Consoles

    $btnConnect.IsEnabled = ($consoles.Count -gt 0) -and (-not $script:busy)
    if ($consoles.Count -eq 0) {
        Set-Message 'msg.none' @() 'warn'
    } elseif ($ShowMessage) {
        Set-Message 'msg.loaded' @($consoles.Count) 'ok'
    }
}

function Start-Task {
    param(
        [ValidateSet('connect', 'disconnect')][string]$Kind,
        [string]$Secret
    )
    $shell = [powershell]::Create()
    if ($Kind -eq 'connect') {
        $null = $shell.AddScript($connectBody).AddParameter('baseUrl', $script:ApiBase).
            AddParameter('secret', $Secret).AddParameter('timeoutSeconds', $TimeoutSeconds).AddParameter('token', $script:authToken)
    } else {
        $null = $shell.AddScript($disconnectBody).AddParameter('baseUrl', $script:ApiBase).AddParameter('token', $script:authToken)
    }
    $handle = $shell.BeginInvoke()
    $taskTimer.Start()
    $script:task = [pscustomobject]@{
        Kind    = $Kind
        Secret  = $Secret
        Shell   = $shell
        Handle  = $handle
        Started = Get-Date
    }
}

function Resolve-TaskMessage {
    param($Result, [string]$Kind)
    if (-not $Result) {
        return @{ Key = 'msg.taskfail'; Arguments = @('?'); Kind = 'error' }
    }
    if ($Result.Ok) {
        if ($Kind -eq 'disconnect') { return @{ Key = 'msg.disconnected'; Arguments = @(); Kind = 'ok' } }
        return @{ Key = 'msg.tunnelup'; Arguments = @(); Kind = 'ok' }
    }
    switch ($Result.Code) {
        'password' { return @{ Key = 'msg.password'; Arguments = @(); Kind = 'warn' } }
        'timeout' { return @{ Key = 'msg.timeout'; Arguments = @($Result.Detail); Kind = 'warn' } }
        default { return @{ Key = 'msg.error'; Arguments = @($Result.Detail); Kind = 'error' } }
    }
}

function Complete-Task {
    $task = $script:task
    if (-not $task) { return }
    try {
        $output = $task.Shell.EndInvoke($task.Handle)
        $result = $output | Select-Object -Last 1
        if (-not $result) {
            $errorText = ($task.Shell.Streams.Error | ForEach-Object { $_.ToString() }) -join '; '
            if (-not $errorText) { $errorText = '?' }
            Set-Message 'msg.taskfail' @($errorText) 'error'
        } else {
            $message = Resolve-TaskMessage -Result $result -Kind $task.Kind
            Set-Message $message.Key $message.Arguments $message.Kind
            if ($task.Kind -eq 'connect' -and $script:cancelConnect) {
                $script:cancelConnect = $false
                $script:disconnectAfterTask = $true
            } elseif ($result.Ok -and $task.Kind -eq 'connect') {
                $script:desiredSecret = $task.Secret
                $script:userDisconnected = $false
                # Kein Zurücksetzen des Zählers hier: kurze Verbindungen dürfen die
                # Endlosschleife nicht neu starten. Reset erst nach 30 s Stabilität.
                $script:connectedAt = Get-Date
            }
        }
    } catch {
        Set-Message 'msg.taskfail' @($_.Exception.Message) 'error'
    } finally {
        $task.Shell.Dispose()
        $script:task = $null
        $script:reconnecting = $false
        $taskTimer.Stop()
        Set-Busy $false
        if ($script:disconnectAfterTask) {
            $script:disconnectAfterTask = $false
            Start-Task -Kind 'disconnect'
        }
        Update-StatusUi
    }
}

function Wait-TaskResult {
    param([int]$WaitSeconds = 30)
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    $result = $null
    while ($script:task -and (Get-Date) -lt $deadline) {
        if ($script:task.Handle.IsCompleted) {
            $output = $script:task.Shell.EndInvoke($script:task.Handle)
            $result = $output | Select-Object -Last 1
            $script:task.Shell.Dispose()
            $script:task = $null
            break
        }
        Start-Sleep -Milliseconds 100
    }
    return $result
}

function Apply-Language {
    $window.Title = T 'app.title'
    $txtSubtitle.Text = T 'banner.sub'
    $txtCredit.Text = T 'credit'
    $txtTitleTag.Text = T 'title.tagline'
    $lblLang.Text = T 'lang'
    $txtVersion.Text = $script:Version
    $txtListTitle.Text = ':: ' + (T 'list.title')
    $columns = $lstConsoles.View.Columns
    $columns[0].Header = T 'col.idx'
    $columns[1].Header = T 'col.name'
    $columns[2].Header = T 'col.model'
    $columns[3].Header = T 'col.ip'
    $columns[4].Header = T 'col.source'
    Update-SortHeaders
    $btnRefresh.Content = T 'btn.refresh'
    $btnConnect.Content = T 'btn.connect'
    $btnDisconnect.Content = T 'btn.disconnect'
    $btnDoctor.Content = T 'btn.selftest'
    $btnClose.Content = T 'btn.close'
    $lblPrompt.Text = T 'prompt'
    Render-Consoles
    Update-StatusUi
    if ($script:message) { Show-StoredMessage }
}

function Show-DoctorDialog {
    param([string[]]$Lines)

    $dialog = New-Object Windows.Window
    $dialog.Title = ':: ' + (T 'doctor.title')
    $dialog.Width = 620
    $dialog.SizeToContent = 'Height'
    $dialog.WindowStartupLocation = 'CenterOwner'
    $dialog.ResizeMode = 'NoResize'
    $dialog.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#070B09')
    $dialog.Foreground = $brushText
    $dialog.FontFamily = [Windows.Media.FontFamily]::new($mono)
    $dialog.Owner = $window

    $outer = New-Object Windows.Controls.Border
    $outer.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#0C1310')
    $outer.BorderBrush = [Windows.Media.BrushConverter]::new().ConvertFromString('#1E3A2C')
    $outer.BorderThickness = [Windows.Thickness]::new(1)
    $outer.Padding = [Windows.Thickness]::new(16)
    $outer.Margin = [Windows.Thickness]::new(12)

    $stack = New-Object Windows.Controls.StackPanel
    $title = New-Object Windows.Controls.TextBlock
    $title.Text = ':: ' + (T 'doctor.title')
    $title.Foreground = $brushAccent
    $title.FontWeight = 'Bold'
    $title.Margin = [Windows.Thickness]::new(0, 0, 0, 10)
    [void]$stack.Children.Add($title)

    $body = New-Object Windows.Controls.TextBlock
    $body.Text = ($Lines -join [Environment]::NewLine)
    $body.Foreground = $brushText
    $body.FontSize = 12
    $body.TextWrapping = 'Wrap'
    [void]$stack.Children.Add($body)

    $okButton = New-Object Windows.Controls.Button
    $okButton.Content = T 'ok'
    $okButton.Margin = [Windows.Thickness]::new(0, 14, 0, 0)
    $okButton.HorizontalAlignment = 'Right'
    $okButton.Padding = [Windows.Thickness]::new(16, 6, 16, 6)
    $okButton.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#123A22')
    $okButton.Foreground = $brushAccent
    $okButton.BorderBrush = $brushAccent
    $okButton.Add_Click({ $dialog.Close() })
    [void]$stack.Children.Add($okButton)

    $outer.Child = $stack
    $dialog.Content = $outer
    [void]$dialog.ShowDialog()
}

$script:suppressLanguageEvent = $true
$cmbLanguage.ItemsSource = @('Deutsch', 'English')
$cmbLanguage.SelectedIndex = if ($script:language -eq 'en') { 1 } else { 0 }
$script:suppressLanguageEvent = $false

$cmbLanguage.Add_SelectionChanged({
    if ($script:suppressLanguageEvent) { return }
    $script:language = if ($cmbLanguage.SelectedIndex -eq 1) { 'en' } else { 'de' }
    Apply-Language
    Set-Message 'msg.lang' @($script:strings[$script:language]['lang']) 'info'
})

function Move-FocusFromList {
    param([bool]$Backward)
    if ($Backward) {
        [void]$cmbLanguage.Focus()
    } else {
        [void]$btnRefresh.Focus()
    }
}

# Fokus auf den ausgewählten Listeneintrag setzen: In WPF verarbeitet der
# ListViewItem die Pfeiltasten, nicht die ListView selbst.
function Test-FullscreenForeground {
    # True, wenn im Vordergrund ein Fenster läuft, das den kompletten Monitor füllt
    # (typisch für Spiele im Vollbild). Dann darf die App nicht aktivieren.
    try {
        $handle = [Native.Focus]::GetForegroundWindow()
        if ($handle -eq [IntPtr]::Zero) { return $false }
        $rect = New-Object Native.Focus+RECT
        if (-not [Native.Focus]::GetWindowRect($handle, [ref]$rect)) { return $false }
        $screen = [System.Windows.Forms.Screen]::FromHandle($handle)
        $bounds = $screen.Bounds
        $width = $rect.Right - $rect.Left
        $height = $rect.Bottom - $rect.Top
        return (($width -ge ($bounds.Width - 8)) -and ($height -ge ($bounds.Height - 8)))
    } catch {
        return $false
    }
}

function Focus-SelectedConsole {
    if ($lstConsoles.SelectedIndex -lt 0 -and $script:consoles.Count -gt 0) {
        $lstConsoles.SelectedIndex = 0
    }
    $index = $lstConsoles.SelectedIndex
    if ($index -ge 0) {
        $container = $lstConsoles.ItemContainerGenerator.ContainerFromIndex($index)
        if ($container) {
            [void]$container.Focus()
            return
        }
    }
    [void]$lstConsoles.Focus()
}

# Wird die Liste per TAB betreten, landet der Fokus auf dem Container;
# auf den ausgewählten Eintrag umleiten, damit Pfeiltasten sofort wirken.
$lstConsoles.Add_GotKeyboardFocus({
    param($sender, $eventArgs)
    if ($eventArgs.NewFocus -eq $lstConsoles) {
        $index = if ($lstConsoles.SelectedIndex -ge 0) { $lstConsoles.SelectedIndex } else { 0 }
        $container = $lstConsoles.ItemContainerGenerator.ContainerFromIndex($index)
        if ($container) {
            [void]$container.Focus()
        }
    }
})

function Move-ConsoleSelection {
    param([int]$Delta, [switch]$Absolute, [int]$Target = 0)
    $count = $script:consoles.Count
    if ($count -eq 0) { return }
    if ($Absolute) {
        $newIndex = [Math]::Max(0, [Math]::Min($count - 1, $Target))
    } else {
        $index = $lstConsoles.SelectedIndex
        if ($index -lt 0) { $index = 0 }
        $newIndex = [Math]::Max(0, [Math]::Min($count - 1, $index + $Delta))
    }
    $lstConsoles.SelectedIndex = $newIndex
    if ($lstConsoles.SelectedItem) {
        $lstConsoles.ScrollIntoView($lstConsoles.SelectedItem)
    }
    Focus-SelectedConsole
}

# Pfeiltasten selbst behandeln: unabhängig davon, ob WPF den Fokus auf dem
# Container oder der Liste hält, bewegt sich die Auswahl zuverlässig.
$lstConsoles.Add_PreviewKeyDown({
    param($sender, $eventArgs)

    switch ($eventArgs.Key) {
        ([Windows.Input.Key]::Down) {
            $eventArgs.Handled = $true
            Move-ConsoleSelection -Delta 1
        }
        ([Windows.Input.Key]::Up) {
            $eventArgs.Handled = $true
            Move-ConsoleSelection -Delta -1
        }
        ([Windows.Input.Key]::PageDown) {
            $eventArgs.Handled = $true
            Move-ConsoleSelection -Delta 10
        }
        ([Windows.Input.Key]::PageUp) {
            $eventArgs.Handled = $true
            Move-ConsoleSelection -Delta -10
        }
        ([Windows.Input.Key]::Home) {
            $eventArgs.Handled = $true
            Move-ConsoleSelection -Absolute -Target 0
        }
        ([Windows.Input.Key]::End) {
            $eventArgs.Handled = $true
            Move-ConsoleSelection -Absolute -Target ($script:consoles.Count - 1)
        }
        ([Windows.Input.Key]::Tab) {
            $eventArgs.Handled = $true
            $shift = ([Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Shift) -ne 0
            Move-FocusFromList -Backward $shift
        }
    }
})

# Shift+TAB vom ersten Button zurück in die Konsolenliste.
$btnRefresh.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq [Windows.Input.Key]::Tab -and
        (([Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Shift) -ne 0)) {
        $eventArgs.Handled = $true
        Focus-SelectedConsole
    }
})

$btnRefresh.Add_Click({
    if ($script:busy) { return }
    Set-Busy $true
    try {
        Update-ConsolesUi
        Update-StatusUi
    } finally {
        Set-Busy $false
    }
})

$lstConsoles.Add_MouseDoubleClick({
    if ($script:busy) { return }
    $btnConnect.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
})

$btnConnect.Add_Click({
    if ($script:busy) { return }
    $selected = $lstConsoles.SelectedItem
    if (-not $selected) {
        Set-Message 'msg.select' @() 'warn'
        return
    }
    if ($script:state -eq 'connection.state.established') {
        Set-Message 'msg.already' @() 'warn'
        return
    }
    Set-Busy $true
    Set-Message 'msg.connecting' @($selected.Name)
    $script:autoReconnectAttempts = 0
    $script:nextReconnectAt = [DateTime]::MinValue
    $script:userDisconnected = $false
    $script:cancelConnect = $false
    Start-Task -Kind 'connect' -Secret $selected.Secret
})

$btnDisconnect.Add_Click({
    $script:userDisconnected = $true
    if ($script:busy) {
        # Laufender Aufbau: Nutzerabbruch hat Vorrang, Trennen folgt nach Abschluss.
        $script:cancelConnect = $true
        $script:desiredSecret = ''
        $script:autoReconnectAttempts = 0
        $script:nextReconnectAt = [DateTime]::MinValue
        Set-Message 'msg.disconnecting'
        return
    }
    if ($script:state -ne 'connection.state.established' -and $script:state -ne 'connection.state.connecting') {
        Set-Message 'msg.notconnected' @() 'warn'
        return
    }
    Set-Busy $true
    Set-Message 'msg.disconnecting'
    # Vom Nutzer gewollt: keine automatische Wiederverbindung.
    $script:desiredSecret = ''
    $script:autoReconnectAttempts = 0
    $script:nextReconnectAt = [DateTime]::MinValue
    Start-Task -Kind 'disconnect'
})

$btnDoctor.Add_Click({
    if ($script:busy) { return }
    $lines = [System.Collections.Generic.List[string]]::new()
    $service = Get-Service -Name 'wifiman-desktop' -ErrorAction SilentlyContinue
    if ($service) {
        $lines.Add(('[+] {0,-14}: {1}' -f (T 'doctor.service'), ('{0} ({1})' -f $service.Status, $service.StartType)))
    } else {
        $lines.Add(('[!] {0,-14}: {1}' -f (T 'doctor.service'), (T 'doctor.notfound')))
    }
    foreach ($probe in @('teleport/connection/status', 'networking/interfaces')) {
        $stopwatch = [Diagnostics.Stopwatch]::StartNew()
        try {
            $null = Invoke-Api -Method GET -Path $probe
            $stopwatch.Stop()
            $lines.Add(('    {0,-30} : {1,5:N0} ms' -f $probe, $stopwatch.ElapsedMilliseconds))
        } catch {
            $stopwatch.Stop()
            $lines.Add(('    {0,-30} : {1}' -f $probe, (T 'doctor.probe.fail' @($stopwatch.ElapsedMilliseconds))))
        }
    }
    $gui = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ProcessName -like '*wifiman*' -and $_.ProcessName -notlike '*desktopd*'
        })
    if ($gui.Count -gt 0) {
        $lines.Add(('[!] {0,-14}: {1}' -f (T 'doctor.gui'), (T 'doctor.gui.running' @(($gui.ProcessName -join ', ')))))
        $lines.Add(('    {0}' -f (T 'doctor.gui.hint')))
    } else {
        $lines.Add(('[+] {0,-14}: {1}' -f (T 'doctor.gui'), (T 'doctor.gui.stopped')))
    }
    $lines.Add(('[=] {0,-14}: {1}' -f (T 'doctor.consoles'), $script:consoles.Count))
    Show-DoctorDialog -Lines $lines.ToArray()
})

$btnClose.Add_Click({ $window.Close() })

$lstConsoles.Add_KeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq 'Enter' -and -not $script:busy) {
        $btnConnect.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    }
})

$window.Add_SourceInitialized({
    try {
        if (-not ('NativeDwm' -as [type])) {
            Add-Type -Namespace Native -Name Dwm -MemberDefinition @'
[DllImport("dwmapi.dll")]
public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
'@
        }
        $helper = New-Object Windows.Interop.WindowInteropHelper($window)
        $handle = $helper.Handle
        if ($handle -ne [IntPtr]::Zero) {
            $enabled = 1
            # 20 = DWMWA_USE_IMMERSIVE_DARK_MODE (Windows 10 1809+), 19 = ältere Builds
            if ([Native.Dwm]::DwmSetWindowAttribute($handle, 20, [ref]$enabled, 4) -ne 0) {
                [void][Native.Dwm]::DwmSetWindowAttribute($handle, 19, [ref]$enabled, 4)
            }
        }
    } catch {
    }
})

function Set-InitialWindowHeight {
    try {
        if ($script:heightInitialized) { return }
        $script:heightInitialized = $true
        $window.UpdateLayout()
        $rowHeight = 27.0
        if ($lstConsoles.Items.Count -gt 0) {
            $container = $lstConsoles.ItemContainerGenerator.ContainerFromIndex(0)
            if ($container -and $container.ActualHeight -gt 0) { $rowHeight = $container.ActualHeight }
        }
        $overhead = $window.ActualHeight - $lstConsoles.ActualHeight
        $desired = $overhead + ($rowHeight * 20) + 10
        $workArea = [System.Windows.SystemParameters]::WorkArea
        $maxHeight = [Math]::Max(480, $workArea.Height - 40)
        $window.Height = [Math]::Min($desired, $maxHeight)
    } catch {
    }
}

$window.Add_Loaded({
    # Fokus direkt auf die Konsolenliste: Pfeiltasten funktionieren sofort,
    # TAB wechselt von dort zu den Schaltflächen.
    if ($lstConsoles.SelectedIndex -lt 0 -and $script:consoles.Count -gt 0) {
        $lstConsoles.SelectedIndex = 0
    }

    # Fenster aktivieren, damit Tastatureingaben nicht im PowerShell-Fenster landen.
    # Läuft ein Vollbildspiel im Vordergrund, wird NICHT aktiviert.
    $script:suppressAutoFocus = Test-FullscreenForeground
    if (-not $script:suppressAutoFocus) {
        $window.Activate()
        if (-not $window.IsActive) {
            $window.Topmost = $true
            $window.Topmost = $false
            $window.Activate()
        }
        $activateTimer.Start()
        [void]$window.Focus()
    }
    $window.Dispatcher.BeginInvoke(
        [Windows.Threading.DispatcherPriority]::Loaded,
        [Action] { Set-InitialWindowHeight; Focus-SelectedConsole }) | Out-Null
})

$window.Add_Closed({
    # Beim Schließen (X oder SCHLIESSEN) den Tunnel sauber trennen, damit die
    # Verbindung nicht ohne Client weiterläuft.
    try {
        # Immer ein Off senden: der Aufruf ist idempotent und funktioniert auch,
        # wenn der zuletzt gepollte Zustand veraltet war. Zwei Versuche, damit ein
        # kurzer Daemon-Stau den sauberen Abbau nicht verhindert.
        for ($offAttempt = 0; $offAttempt -lt 2; $offAttempt++) {
            try {
                $null = Invoke-Api -Method POST -Path 'teleport/off' -Body @{}
                break
            } catch {
                Start-Sleep -Milliseconds 300
            }
        }
    } catch {
    }
    # Nur unseren eigenen Präsenz-Prozess beenden, niemals die echte GUI.
    try {
        $shimPath = Join-Path $PSScriptRoot 'WiFiman Desktop.exe'
        Get-Process -Name 'WiFiman Desktop' -ErrorAction SilentlyContinue | ForEach-Object {
            $processPath = ''
            try { $processPath = $_.Path } catch { }
            if ($_.Id -ne $PID -and $processPath -ieq $shimPath) {
                Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {
    }
    if ($script:presencePid -gt 0) { Stop-Process -Id $script:presencePid -Force -ErrorAction SilentlyContinue }
    # Im Normalbetrieb sofort beenden: ausstehende Hintergrund-Threads
    # (WebSocket/HTTP) dürfen weder Prozess noch Mutex am Leben halten.
    # In Testmodi nicht, sonst ginge die Ausgabe verloren.
    if (-not $script:suppressWindowCloseExit) {
        [Environment]::Exit(0)
    }
})

$statusTimer = [Windows.Threading.DispatcherTimer]::new()
$statusTimer.Interval = [TimeSpan]::FromSeconds(2)
$statusTimer.Add_Tick({ Update-StatusUi })
$statusTimer.Start()

$taskTimer = [Windows.Threading.DispatcherTimer]::new()
$taskTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$taskTimer.Add_Tick({
    if ($script:task -and $script:task.Handle.IsCompleted) {
        Complete-Task
    }
})

$activateTimer = [Windows.Threading.DispatcherTimer]::new()
$activateTimer.Interval = [TimeSpan]::FromMilliseconds(450)
$activateTimer.Add_Tick({
    try {
        $activateTimer.Stop()
        if (Test-FullscreenForeground) { return }
        if (-not $window.IsActive) {
            $window.Topmost = $true
            $window.Topmost = $false
            $window.Activate()
        }
        if (-not $lstConsoles.IsKeyboardFocusWithin) {
            Focus-SelectedConsole
        }
    } catch {
    }
})

$script:cursorVisible = $true
$cursorTimer = [Windows.Threading.DispatcherTimer]::new()
$cursorTimer.Interval = [TimeSpan]::FromMilliseconds(530)
$cursorTimer.Add_Tick({
    if ($window.WindowState -eq 'Minimized') { return }
    $script:cursorVisible = -not $script:cursorVisible
    $txtCursor.Visibility = if ($script:cursorVisible) { 'Visible' } else { 'Hidden' }
})
$cursorTimer.Start()

Apply-Language
Update-StatusUi
Update-ConsolesUi
if (-not $headlessMode) { Start-KeepAliveWebSocket; Start-AppPresenceShim }

if ($ScreenshotPath) {
    $statusTimer.Stop(); $taskTimer.Stop(); $cursorTimer.Stop()
    if (Test-FullscreenForeground) { $window.ShowActivated = $false }
    $window.Show()
    $window.Dispatcher.Invoke([Action] {}, 'Background')
    Start-Sleep -Milliseconds 700

    $content = [Windows.FrameworkElement]$window.Content
    $scale = 1.5
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(
        [int]($content.ActualWidth * $scale),
        [int]($content.ActualHeight * $scale),
        [double](96 * $scale),
        [double](96 * $scale),
        [Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($content)

    $encoder = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $absolute = [IO.Path]::GetFullPath((Join-Path (Get-Location).Path $ScreenshotPath))
    $directory = Split-Path -Parent $absolute
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    $stream = [IO.File]::Create($absolute)
    $encoder.Save($stream)
    $stream.Close()

    $window.Close()
    "Screenshot: $absolute ($($bitmap.PixelWidth)x$($bitmap.PixelHeight))"
    exit 0
}

if ($FocusTest) {
    $statusTimer.Stop(); $taskTimer.Stop(); $cursorTimer.Stop()
    if (Test-FullscreenForeground) { $window.ShowActivated = $false }
    $window.Show()
    $window.Dispatcher.Invoke([Action] {}, 'Background')
    Start-Sleep -Milliseconds 400

    function Get-FocusLabel {
        param($Element)
        if (-not $Element) { return '' }
        $name = ''
        if ($Element -is [Windows.FrameworkElement]) { $name = $Element.Name }
        return ('{0}:{1}' -f $Element.GetType().Name, $name)
    }

    $report = [ordered]@{}
    $report.FullscreenForeground = Test-FullscreenForeground
    $report.IsActive = $window.IsActive
    $report.SelectedIndex = $lstConsoles.SelectedIndex
    $report.Start = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)

    # Pfeiltasten funktional prüfen: KeyDown auf dem fokussierten Element auslösen.
    $report.SelectedBefore = $lstConsoles.SelectedIndex
    $source = [Windows.PresentationSource]::FromVisual($window)
    $down = New-Object Windows.Input.KeyEventArgs(
        [Windows.Input.Keyboard]::PrimaryDevice, $source, [Environment]::TickCount, [Windows.Input.Key]::Down)
    $down.RoutedEvent = [Windows.Input.Keyboard]::PreviewKeyDownEvent
    ([Windows.Input.Keyboard]::FocusedElement).RaiseEvent($down)
    $report.DownHandled = $down.Handled
    $report.SelectedAfterDown = $lstConsoles.SelectedIndex

    $report.DirectBefore = $lstConsoles.SelectedIndex
    Move-ConsoleSelection -Delta 1
    $report.DirectAfter = $lstConsoles.SelectedIndex
    Move-ConsoleSelection -Absolute -Target 0

    $down2 = New-Object Windows.Input.KeyEventArgs(
        [Windows.Input.Keyboard]::PrimaryDevice, $source, [Environment]::TickCount, [Windows.Input.Key]::Down)
    $down2.RoutedEvent = [Windows.Input.Keyboard]::PreviewKeyDownEvent
    ([Windows.Input.Keyboard]::FocusedElement).RaiseEvent($down2)
    $report.SelectedAfterDown2 = $lstConsoles.SelectedIndex

    $up = New-Object Windows.Input.KeyEventArgs(
        [Windows.Input.Keyboard]::PrimaryDevice, $source, [Environment]::TickCount, [Windows.Input.Key]::Up)
    $up.RoutedEvent = [Windows.Input.Keyboard]::PreviewKeyDownEvent
    ([Windows.Input.Keyboard]::FocusedElement).RaiseEvent($up)
    $report.SelectedAfterUp = $lstConsoles.SelectedIndex

    Move-FocusFromList -Backward $false
    $report.ListTabForward = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)

    [void]$lstConsoles.Focus()
    Move-FocusFromList -Backward $true
    $report.ListShiftTab = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)

    [void]$btnRefresh.Focus()
    $report.ButtonStart = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)
    $null = ([Windows.Input.Keyboard]::FocusedElement).MoveFocus([Windows.Input.TraversalRequest]::new([Windows.Input.FocusNavigationDirection]::Next))
    $report.ButtonNext1 = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)
    $null = ([Windows.Input.Keyboard]::FocusedElement).MoveFocus([Windows.Input.TraversalRequest]::new([Windows.Input.FocusNavigationDirection]::Next))
    $report.ButtonNext2 = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)
    $null = ([Windows.Input.Keyboard]::FocusedElement).MoveFocus([Windows.Input.TraversalRequest]::new([Windows.Input.FocusNavigationDirection]::Previous))
    $report.ButtonPrevious = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)

    [void]$btnClose.Focus()
    $null = ([Windows.Input.Keyboard]::FocusedElement).MoveFocus([Windows.Input.TraversalRequest]::new([Windows.Input.FocusNavigationDirection]::Next))
    $report.CloseNext = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)

    [void]$cmbLanguage.Focus()
    $null = ([Windows.Input.Keyboard]::FocusedElement).MoveFocus([Windows.Input.TraversalRequest]::new([Windows.Input.FocusNavigationDirection]::Next))
    $report.ComboNext = Get-FocusLabel ([Windows.Input.Keyboard]::FocusedElement)

    $window.Close()
    $report | ConvertTo-Json -Compress
    exit 0
}

if ($SimulateDisconnect) {
    $statusTimer.Stop(); $taskTimer.Stop(); $cursorTimer.Stop()
    Start-Task -Kind 'disconnect'
    $result = Wait-TaskResult
    $window.Close()
    [pscustomobject]@{
        Ok      = if ($result) { $result.Ok } else { $false }
        Language = $script:language
        Code    = if ($result) { $result.Code } else { 'none' }
        Detail  = if ($result) { $result.Detail } else { '' }
        Message = if ($result) { (T (Resolve-TaskMessage -Result $result -Kind 'disconnect').Key) } else { '?' }
    } | ConvertTo-Json -Compress
    exit 0
}

if ($SimulateConnect) {
    $statusTimer.Stop(); $taskTimer.Stop(); $cursorTimer.Stop()
    Start-Task -Kind 'connect' -Secret $SimulateSecret
    $result = Wait-TaskResult
    $window.Close()
    $message = if ($result) { Resolve-TaskMessage -Result $result -Kind 'connect' } else { @{ Key = 'msg.taskfail'; Arguments = @('?'); Kind = 'error' } }
    [pscustomobject]@{
        Ok       = if ($result) { $result.Ok } else { $false }
        Language = $script:language
        State    = if ($result) { $result.State } else { '' }
        Code     = if ($result) { $result.Code } else { 'none' }
        Message  = (T $message.Key $message.Arguments)
    } | ConvertTo-Json -Compress
    exit 0
}

if ($TestMode) {
    $statusTimer.Stop(); $taskTimer.Stop(); $cursorTimer.Stop()
    $result = [pscustomobject]@{
        Language  = $script:language
        Consoles  = $script:consoles.Count
        State     = $script:state
        Service   = $txtServiceLine.Text
        StateLine = $txtStateLine.Text
        FirstName = if ($script:consoles.Count -gt 0) { $script:consoles[0].Name } else { '' }
        Buttons   = ('{0} | {1}' -f $btnConnect.Content, $btnClose.Content)
        Version   = $script:Version
        Font      = $script:uiFont
        Message   = $txtMessage.Text
    }
    $window.Close()
    $result | ConvertTo-Json -Compress
    exit 0
}

if (Test-FullscreenForeground) { $window.ShowActivated = $false }
$null = $window.ShowDialog()
