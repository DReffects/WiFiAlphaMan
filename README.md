# WiFiAlphaMan

**MAKE WIFI ALPHA AGAIN.**

**A terminal-style VPN console for Ubiquiti WiFiman Teleport — without the WiFiman GUI.**

WiFiAlphaMan talks to the local `wifiman-desktopd` daemon on `127.0.0.1:63150`,
lists your Teleport consoles, connects and disconnects, and shows live traffic and
tunnel details in a dark ASCII interface. German/English UI, portable, no installer.

![WiFiAlphaMan](screenshot.png)

> Not affiliated with, endorsed by, or supported by Ubiquiti Inc.
> No Ubiquiti software is bundled or redistributed by this repository.

## Background

The WiFiman Desktop client is known for a constant CPU load: its GUI keeps scanning
Wi-Fi, discovering networks and polling the daemon. On thin clients and battery-powered
devices this turns into battery drain, heat and fan noise — reported by users in
Ubiquiti's community:

> [WiFiman Desktop: Constant CPU usage / battery drain / overheating / thin clients](https://community.ui.com/questions/WifiMan-Desktop-Constant-CPU-usage-battery-drain-overheating-thin-clients/fd74bad2-1385-4fa6-a18f-e28f15f503e4)

WiFiAlphaMan was started from that problem. It does **not** launch the WiFiman GUI at
all: it only talks to the local `wifiman-desktopd` daemon (one status request every two
seconds, roughly 1–2 ms), renders a small WPF window and otherwise stays idle. The
daemon's own background discovery still runs, but the additional GUI load disappears —
which is exactly what matters on thin clients and laptops.

---

## Features

- **ASCII / Matrix UI** — custom green title bar, matrix-style scrollbar, `WIFIALPHAMAN` banner
- **Console list** — name, model, IP and source; sortable by clicking a column header
- **Connect / disconnect** — per console, with uptime (`HH:MM:SS`) and clear state colours
- **Live traffic** — total (GB) and current throughput (Mbps), plus a game-scaled
  traffic quote (e.g. *“GTA: San Andreas — Ah shit, here we download again.”*)
- **Tunnel panel** — IPv4, IPv6, gateway (peer endpoint) and DNS of the active tunnel
- **Automatic reconnect** — exponential backoff when the daemon drops the tunnel
- **Disconnect has priority** — an explicit disconnect never triggers a reconnect,
  even if clicked while the connection is still being established
- **Clean shutdown** — closing the window sends `Teleport.Off`, so the tunnel and the
  WireGuard service are removed properly
- **German / English** — selected automatically from the OS language
- **Portable** — two files, no installer, no Python/Node, no background service of its own

## Traffic levels

WiFiAlphaMan tracks the total traffic of the current session and turns it into a
game-scaled level. The level appears in the list header, e.g.
`:: TELEPORT CONSOLES :: Level 11: Ah shit, here we download again.`

| Level | Data volume | Game | Quote |
| ---: | ---: | --- | --- |
| 0 | 0 bytes | 0 BYTES. 0 GAINS | All Talk, no Traffic. |
| 1 | 5 MB | Wing Commander | Floppy Disk Energy. |
| 2 | 5.5 MB | DOOM | Yes, your VPN can run DOOM. |
| 3 | 15 MB | DOOM II | Hell has bandwidth. |
| 4 | 25 MB | Duke Nukem 3D | It's time to kick ass and transfer bytes. |
| 5 | 80 MB | Quake | Quad Damage. Quad Traffic. |
| 6 | 400 MB | Half-Life | Half-Life 3 still not found. |
| 7 | 600 MB | Age of Empires II | Wololo! Your packets are mine. |
| 8 | 950 MB | Diablo II | Stay awhile and download. |
| 9 | 1.5 GB | Battlefield 1942 | Enemy bandwidth spotted. |
| 10 | 2.2 GB | DOOM 3 | Rip and transfer. |
| 11 | 4.7 GB | GTA: San Andreas | Ah shit, here we download again. |
| 12 | 6 GB | TES IV: Oblivion | Stop right there, bandwidth criminal! |
| 13 | 12 GB | Crysis | But can your router run Crysis? |
| 14 | 16 GB | GTA IV | Niko, let's go downloading! |
| 15 | 20 GB | Battlefield 3 | Bandwidth superiority achieved. |
| 16 | 50 GB | The Witcher 3 | Toss a byte to your Witcher. |
| 17 | 70 GB | Cyberpunk 2077 | Wake the fuck up, Samurai. |
| 18 | 120 GB | GTA V - Legacy | Wasted. Bandwidth, that is. |
| 19 | 150 GB | Red Dead Redemption 2 | I have a goddamn data plan, Arthur! |
| 20 | 220 GB | GTA VI | Financially irresponsible bandwidth. |

Level 0 already starts at "no traffic at all"; every later level is reached once the
session total exceeds the previous threshold. The counter is per running session and
starts again from zero after the app is restarted.

## Requirements

| Component | Notes |
| --- | --- |
| Windows 10/11 (x64) | Windows PowerShell 5.1 and .NET/WPF are included in Windows |
| WiFiman Desktop | installed, local daemon `wifiman-desktopd` running |
| Teleport consoles | at least one console invited once via the official WiFiman GUI |
| Admin rights | needed to restart the WiFiman service and claim the auth token (1.3.0) |

## Quick start

1. Download both files into the **same folder**:
   - [`scripts/WiFiAlphaman.cmd`](scripts/WiFiAlphaman.cmd)
   - [`scripts/WiFiAlphaman.ps1`](scripts/WiFiAlphaman.ps1)
2. Right-click `WiFiAlphaman.cmd` → **Run as administrator** (UAC).
3. If Windows shows *“The publisher could not be verified”*, choose **Run** once —
   the launcher removes the download mark itself. To skip it entirely:

   ```powershell
   Get-ChildItem -Path "C:\path\to\folder" -Recurse -File | Unblock-File
   ```

The launcher creates `wifiman-desktop.exe` next to itself (a copy of `powershell.exe`).
WiFiman uses that process name to verify that the WiFiman app is running.
When WiFiAlphaMan closes, the copy is removed again.

### What the launcher does

```
UAC elevation
  → stop the WiFiman GUI (it would claim the auth token)
  → restart the WiFiman service
  → read the daemon token from \\.\pipe\wifiman-desktop (within ~7.5 s)
  → start WiFiAlphaMan as "wifiman-desktop.exe" with the token
```

With WiFiman **1.1.3** (no token) the launcher works without the token step and
without admin rights; it then uses the legacy process name `WiFiman Desktop.exe`.

## How it works

- **API** — HTTP on `http://127.0.0.1:63150`, header `X-WiFiman-Client: 1`.
  WiFiman 1.3.0 additionally requires `Authorization: Bearer <token>`.
- **Token** — the 1.3.0 daemon publishes a one-shot token via the named pipe
  `\\.\pipe\wifiman-desktop` and exits if nobody reads it within
  `SERVICE_AUTH_TIMEOUT` (7.5 s). The launcher therefore reads the token *before*
  starting the UI and passes it on.
- **App-running check** — the 1.3.0 daemon tears the tunnel down when no process named
  `wifiman-desktop.exe` exists (1.1.3 checked `WiFiman Desktop.exe`).
- **Tunnel data** — read from the active WireGuard adapter (`WireGuard Tunnel` / `wgwfm*`,
  or `utun*` on 1.1.3) and from the matching `*.conf` file, which the daemon deletes
  after ~60 s. Values are cached per connection.
- **No patching** — WiFiAlphaMan neither modifies nor redistributes Ubiquiti binaries.
  It only uses the local daemon API and the token pipe.

## Compatibility

| WiFiman Desktop | Status |
| --- | --- |
| 1.3.x | supported (token auth, `wifiman-desktop.exe` presence) |
| 1.1.3 | supported (no auth, `WiFiman Desktop.exe` presence) |

The tool is feature-based, not version-based: if a token is available it uses
authenticated mode, otherwise legacy mode.

## Troubleshooting

| Symptom | Cause / fix |
| --- | --- |
| `DAEMON : NICHT ERREICHBAR` | WiFiman service stopped or hung → run `WiFiAlphaman.cmd` as admin (restarts it) |
| `unauthorized` (401) | the WiFiman GUI claimed the token first → close the GUI and start again |
| Connect cancels after a few seconds | app-running check fails → always start via `WiFiAlphaman.cmd` |
| Tunnel panel stays empty | adapter/conf not found → check `C:\Program Files\WiFiman Desktop` for `wgwfm*.conf` |
| Double “unknown publisher” prompt | unblock the files once (see Quick start) |

## Security & privacy

- All communication stays on `127.0.0.1`; no telemetry, no cloud calls.
- Invitation secrets are read from the local daemon for the session only and are
  never written to disk by WiFiAlphaMan.
- The tool needs admin rights once per start (1.3.0) for the service restart only.

## Disclaimer

This is an independent client for a locally installed product. It contains no
Ubiquiti code, binaries or assets. “WiFiman”, “UniFi” and “Ubiquiti” are trademarks
of Ubiquiti Inc. Use at your own risk.

## License

[MIT](LICENSE) © 2026 DReffects

---

## Deutsch

**MAKE WIFI ALPHA AGAIN.**

**WiFiAlphaMan** ist eine Terminal-Oberfläche für Ubiquiti WiFiman Teleport, die ohne
die WiFiman-GUI arbeitet. Sie nutzt die lokale Daemon-API auf `127.0.0.1:63150`,
listet alle Teleport-Konsolen, verbindet und trennt, zeigt Live-Traffic sowie
IPv4/IPv6/Gateway/DNS und verbindet bei Abbrüchen automatisch neu.

**Schnellstart:** `scripts\WiFiAlphaman.cmd` und `scripts\WiFiAlphaman.ps1` in einen
beliebigen, beschreibbaren Ordner kopieren, `.cmd` als Administrator starten.
Der Starter beendet die WiFiman-GUI, startet den Dienst neu, holt den Auth-Token
(ab 1.3.0) und startet die App als `wifiman-desktop.exe`. Beim Schließen wird die
Verbindung sauber getrennt und die Kopie entfernt.

**Getestet:** WiFiman Desktop 1.1.3 und 1.3.x unter Windows 10/11 mit PowerShell 5.1.
