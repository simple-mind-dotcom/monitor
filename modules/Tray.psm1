# Symbole per Codepoint, damit die Datei auch ohne UTF-8-BOM korrekt funktioniert.
$script:Sym = @{
    Pause = [char]0x23F8                       # ⏸
    Play  = [char]0x25B6                       # ▶
    Stop  = [char]0x23F9                       # ⏹
    Live  = [char]0x25CF                       # ●
    Off   = [char]0x25CB                       # ○
    Warn  = [char]0x26A0                       # ⚠
    Timer = [char]0x23F1                       # ⏱
    Disk  = [char]::ConvertFromUtf32(0x1F4BE)  # 💾
    Dash  = [char]0x2013                       # –
    Folder = [char]::ConvertFromUtf32(0x1F4C1) # 📁
	Down = [char]0x2B07
}

function New-StatusIcon {
    param([Parameter(Mandatory)][System.Drawing.Color]$Color)
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $brush = New-Object System.Drawing.SolidBrush $Color
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(170, 0, 0, 0)), 2
    $g.FillEllipse($brush, 3, 3, 26, 26)
    $g.DrawEllipse($pen, 3, 3, 26, 26)
    $g.Dispose(); $brush.Dispose(); $pen.Dispose()
    # Das HICON-Handle bleibt bewusst für die Prozesslaufzeit offen (nur 3 Icons, einmal erzeugt).
    $icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    return $icon
}

function Initialize-Tray {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State)

    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $notify = New-Object System.Windows.Forms.NotifyIcon
    $State.Tray.Icons = @{
        Idle      = New-StatusIcon -Color ([System.Drawing.Color]::FromArgb(128, 128, 128))
        Recording = New-StatusIcon -Color ([System.Drawing.Color]::FromArgb(220, 40, 40))
        Paused    = New-StatusIcon -Color ([System.Drawing.Color]::FromArgb(240, 160, 20))
    }
    $notify.Icon = $State.Tray.Icons.Idle
    $notify.Text = 'Twitch Monitor'
    $notify.ContextMenuStrip = $menu
    $notify.Visible = $true
	$notify.add_DoubleClick({
		try { if (Get-Command Show-MainWindow -ErrorAction SilentlyContinue) { Show-MainWindow -State $State } }
		catch { Write-Log -Level ERROR -Message "Tray (Fenster): $($_.Exception.Message)" }
    }.GetNewClosure())
    $State.Tray.NotifyIcon = $notify
    $State.Tray.ContextMenu = $menu

    # Fett-Schrift genau einmal erzeugen. Ein neues Font-Objekt pro Menü-Rebuild war ein
    # GDI-Handle-Leak (~1 Objekt/s): Nach einigen Stunden war das Windows-Limit erreicht,
    # New-Object warf, das Menü blieb leer und "reagierte nicht mehr".
    $State.Tray.BoldFont = New-Object System.Drawing.Font([System.Drawing.SystemFonts]::MenuFont, [System.Drawing.FontStyle]::Bold)
    # Beim Öffnen des Menüs immer frisch aufbauen (Detail-Zeilen wie Aufnahme-Dauer sind sonst veraltet).
    $menu.add_Opening({ Update-Tray -State $State -Force }.GetNewClosure())

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000
    # GetNewClosure: Event-Handler sehen sonst die lokale Variable $State nicht mehr.
    $timer.add_Tick({ Update-Tray -State $State }.GetNewClosure())
    $State.Timers.Tray = $timer
    $timer.Start()
    Update-Tray -State $State
}

function Format-Size {
    param([int64]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    return ('{0:N0} KB' -f ($Bytes / 1KB))
}

function Test-ChannelStatusUnknown {
    # Der Live-Status ist "unbekannt", wenn die letzte Abfrage fehlschlug oder zu lange zurückliegt
    # (3 Abfrageintervalle). Im pausierten Zustand wird nicht abgefragt, das ist also kein Fehler.
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][hashtable]$ChannelState)
    if ($State.IsPaused) { return $false }
    if ($ChannelState.ApiError) { return $true }
    if ($ChannelState.LastCheck) {
        $limit = 3 * [Math]::Max(15, [int]$State.Config.PollInterval)
        return (((Get-Date) - $ChannelState.LastCheck).TotalSeconds -gt $limit)
    }
    return $false
}

$script:TraySignature = $null

function Get-TraySignature {
    # Stabile Signatur des Tray-Menüinhalts: nur statusrelevante Daten (Konfigfehler, Pause,
    # je Kanal Enabled/Live/unknown/recording/Wiedergabe/Titel). Bewusst NICHT Aufnahme-Dauer
    # und -Größe: die ändern sich jede Sekunde und würden den Rebuild sonst wieder animieren.
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][string[]]$Sorted)

    $parts = @('err=' + [bool]$State.ConfigError, 'paused=' + [bool]$State.IsPaused)
    foreach ($name in $Sorted) {
        $cs = $State.Channels[$name]
        $quality = ''
        if (Get-Command Get-PlaybackForChannel -ErrorAction SilentlyContinue) {
            $job = Get-PlaybackForChannel -State $State -Channel $name
            if ($job) { $quality = [string]$job.Quality }
        }
        $unknown = 0
        if (Test-ChannelStatusUnknown -State $State -ChannelState $cs) { $unknown = 1 }
        $recording = 0
        if (Test-ChannelRecording -Channel $name -State $State) { $recording = 1 }
        $parts += ('{0}={1},{2},{3},{4},{5},{6}' -f $name, [int][bool]$cs.Enabled, [bool]$cs.IsLive, $unknown, $recording, $quality, [string]$cs.Title)
    }
    return ($parts -join '|')
}

function Update-Tray {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State, [switch]$Force)

    try {
        $menu = $State.Tray.ContextMenu
        $notify = $State.Tray.NotifyIcon
        if (-not $menu -or -not $notify) { return }

        $recCount = 0
        foreach ($name in @($State.Channels.Keys)) {
            if (Test-ChannelRecording -Channel $name -State $State) { $recCount++ }
        }

        # Icon + Tooltip bei jedem Tick aktualisieren.
        if ($State.ConfigError) { $notify.Icon = $State.Tray.Icons.Paused; $notify.Text = "Twitch Monitor $($script:Sym.Dash) Konfigurationsfehler" }
        elseif ($State.IsPaused) { $notify.Icon = $State.Tray.Icons.Paused; $notify.Text = "Twitch Monitor $($script:Sym.Dash) pausiert" }
        elseif ($recCount -gt 0) { $notify.Icon = $State.Tray.Icons.Recording; $notify.Text = "Twitch Monitor $($script:Sym.Dash) $recCount Aufnahme(n)" }
        else { $notify.Icon = $State.Tray.Icons.Idle; $notify.Text = "Twitch Monitor $($script:Sym.Dash) überwacht" }

        # Ein geöffnetes Menü nicht neu aufbauen (würde schließen/flackern und Klicks verschlucken).
        if ($menu.Visible) { return }

        # Menü nur bei relevanter Änderung neu aufbauen statt bei jedem Tick (Last auf dem
        # UI-Thread; mit -Force beim Öffnen des Menüs wird bewusst neu aufgebaut).
        $sorted = @($State.Channels.Keys | ForEach-Object {
            $c = $State.Channels[$_]
            $p = 2
            if ($c.IsLive -or (Test-ChannelRecording -Channel $_ -State $State)) { $p = 0 }
            elseif (-not $c.Enabled) { $p = 3 }
            elseif (Test-ChannelStatusUnknown -State $State -ChannelState $c) { $p = 1 }
            [pscustomobject]@{ Priority = $p; Name = [string]$_ }
        } | Sort-Object Priority, Name | ForEach-Object { $_.Name })
        if (-not $Force) {
            $signature = Get-TraySignature -State $State -Sorted $sorted
            if ($signature -eq $script:TraySignature) { return }
        }
        $script:TraySignature = Get-TraySignature -State $State -Sorted $sorted

        $old = @($menu.Items)
        $menu.Items.Clear()
        foreach ($o in $old) { $o.Dispose() }
		if (Get-Command Show-MainWindow -ErrorAction SilentlyContinue) {
			$win = $menu.Items.Add('Fenster öffnen')
			$win.Font = $State.Tray.BoldFont
			$win.add_Click({
				try { Show-MainWindow -State $State }
				catch { Write-Log -Level ERROR -Message "Tray (Fenster): $($_.Exception.Message)" }
			}.GetNewClosure())
			[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
		}

        if ($State.ConfigError) {
            $msg = [string]$State.ConfigError
            if ($msg.Length -gt 90) { $msg = $msg.Substring(0, 90) + '...' }
            $item = $menu.Items.Add("$($script:Sym.Warn) Konfigurationsfehler")
            $item.Enabled = $false
            $detail = $menu.Items.Add(("   " + ($msg -replace '&', '&&')))
            $detail.Enabled = $false
            $hint = $menu.Items.Add('   Details: logs\monitor.log')
            $hint.Enabled = $false
        }
        else {
            if ($State.IsPaused) {
                $item = $menu.Items.Add("$($script:Sym.Pause) Pausiert")
                $item.Enabled = $false
            }

            # Live/Aufnahme zuerst, dann Status unbekannt, offline, inaktiv - innerhalb der Gruppen alphabetisch.
            # Inaktive Kanäle werden mit abgefragt und zeigen ihren Live-Status ebenfalls an.
            # ($sorted wurde oben für die Signatur bereits berechnet.)
            foreach ($channel in $sorted) {
                $cs = $State.Channels[$channel]
                $unknown = Test-ChannelStatusUnknown -State $State -ChannelState $cs
                $suffix = if ($unknown) { " ($($script:Sym.Warn) Status unbekannt)" } else { '' }
                $recording = Test-ChannelRecording -Channel $channel -State $State

                # Dauer/Größe einer laufenden Aufnahme (wird im Aufklappmenü des Kanals gezeigt).
                $detailText = ''
                if ($recording -and $cs.StartedAt) {
                    $span = (Get-Date) - $cs.StartedAt
                    $duration = '{0:00}:{1:mm\:ss}' -f [int][Math]::Floor($span.TotalHours), $span
                    $size = Format-Size -Bytes (Get-RecordingSize -Channel $channel -State $State)
                    $detailText = "   $($script:Sym.Timer) $duration  $($script:Sym.Disk) $size"
                }

                $title = [string]$cs.Title
                if ($title.Length -gt 30) { $title = $title.Substring(0, 30) }
                $title = $title -replace '&', '&&'

                if (-not $cs.Enabled) {
                    if ($recording) {
                        $label = "$($script:Sym.Live) $channel (inaktiv $($script:Sym.Dash) Aufnahme läuft)"
                    }
                    elseif ($cs.IsLive) {
                        $label = if ($title) { "$($script:Sym.Live) $channel $($script:Sym.Dash) $title (inaktiv $($script:Sym.Dash) live)" }
                                 else { "$($script:Sym.Live) $channel (inaktiv $($script:Sym.Dash) live)" }
                    }
                    elseif ($unknown) { $label = "$($script:Sym.Warn) $channel (inaktiv - Status unbekannt)" }
                    else { $label = "$($script:Sym.Pause) $channel (inaktiv)" }
                }
                elseif ($cs.IsLive) { $label = "$($script:Sym.Live) $channel $($script:Sym.Dash) $title$suffix" }
                elseif ($unknown) { $label = "$($script:Sym.Warn) $channel (Status unbekannt)" }
                else { $label = "$($script:Sym.Off) $channel (offline)" }

                # Steuerung direkt am Kanal: der Eintrag lässt sich aufklappen und enthält
                # den Überwachen-Schalter sowie die Wiedergabe-Auswahl (statt separater Sammel-Menüs).
                $entry = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList ($label -replace '&', '&&')

                $job = $null
                if (Get-Command Get-PlaybackForChannel -ErrorAction SilentlyContinue) { $job = Get-PlaybackForChannel -State $State -Channel $channel }
                if ($job) {
                    $playInfo = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList "$($script:Sym.Play) Wiedergabe läuft ($([string]$job.Quality))"
                    $playInfo.Enabled = $false
                    [void]$entry.DropDownItems.Add($playInfo)
                }
                if ($detailText) {
                    $detailInfo = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList ($detailText -replace '&', '&&')
                    $detailInfo.Enabled = $false
                    [void]$entry.DropDownItems.Add($detailInfo)
                }
                $monItem = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList "Überwachen"
                $monItem.Checked = [bool]$cs.Enabled
                # GetNewClosure: $channel und $State bleiben pro Eintrag erhalten.
                $monItem.add_Click({
                    try {
                        Set-ChannelEnabled -State $State -Channel $channel -Enabled (-not [bool]$State.Channels[$channel].Enabled)
                        Update-Tray -State $State
                    }
                    catch { Write-Log -Level ERROR -Message "Tray (Kanal umschalten): $($_.Exception.Message)" }
                }.GetNewClosure())
                [void]$entry.DropDownItems.Add($monItem)

                # Aufnahme stoppen, ohne die Überwachung des Kanals zu deaktivieren (der
                # Überwachen-Schalter würde zusätzlich das Monitoring beenden).
                if ($recording -and (Get-Command Stop-ChannelRecording -ErrorAction SilentlyContinue)) {
                    $stopRec = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList "$($script:Sym.Stop) Aufnahme stoppen"
                    $stopRec.add_Click({
                        try {
                            Stop-ChannelRecording -Channel $channel -State $State | Out-Null
                            Update-Tray -State $State
                        }
                        catch { Write-Log -Level ERROR -Message "Tray (Aufnahme stoppen): $($_.Exception.Message)" }
                    }.GetNewClosure())
                    [void]$entry.DropDownItems.Add($stopRec)
                }

                # Wiedergabe-Auswahl direkt am Kanal (nur mit Player-/streamlink-Modul).
                if (Get-Command Request-StreamPlayback -ErrorAction SilentlyContinue) {
                    [void]$entry.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
                    $playHeader = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList "$($script:Sym.Play) Anschauen (streamlink):"
                    $playHeader.Enabled = $false
                    [void]$entry.DropDownItems.Add($playHeader)
                    foreach ($q in (Get-PlaybackQualities)) {
                        $qName = [string]$q.Value
                        $subEntry = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList "  $($q.Label)"
                        $subEntry.add_Click({
                            try { Request-StreamPlayback -State $State -Channel $channel -Quality $qName }
                            catch { Write-Log -Channel 'playback' -Level ERROR -Message "Tray (Wiedergabe): $($_.Exception.Message)" }
                        }.GetNewClosure())
                        [void]$entry.DropDownItems.Add($subEntry)
                    }
                    if ($job) {
                        $stopEntry = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList "$($script:Sym.Stop) Wiedergabe stoppen"
                        $stopEntry.add_Click({
                            try { Stop-StreamPlayback -State $State -Id $job.Id }
                            catch { Write-Log -Channel 'playback' -Level ERROR -Message "Tray (Wiedergabe stoppen): $($_.Exception.Message)" }
                        }.GetNewClosure())
                        [void]$entry.DropDownItems.Add($stopEntry)
                    }
                }

                [void]$menu.Items.Add($entry)
            }
        }

        [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

        # Pause/Fortsetzen und sofortige Prüfung (bisher nur in der GUI möglich).
        if (-not $State.ConfigError -and (Get-Command Pause-Monitor -ErrorAction SilentlyContinue)) {
            $pauseToggle = $menu.Items.Add($(if ($State.IsPaused) { "$($script:Sym.Play) Fortsetzen" } else { "$($script:Sym.Pause) Pausieren" }))
            $pauseToggle.add_Click({
                try {
                    if ($State.IsPaused) { Resume-Monitor -State $State } else { Pause-Monitor -State $State }
                    Update-Tray -State $State -Force
                }
                catch { Write-Log -Level ERROR -Message "Tray (Pausieren/Fortsetzen): $($_.Exception.Message)" }
            }.GetNewClosure())
            if (Get-Command Request-MonitorCycle -ErrorAction SilentlyContinue) {
                $check = $menu.Items.Add("$($script:Sym.Timer) Jetzt prüfen")
                $check.add_Click({
                    try { Request-MonitorCycle -State $State }
                    catch { Write-Log -Level ERROR -Message "Tray (Jetzt prüfen): $($_.Exception.Message)" }
                }.GetNewClosure())
            }
            [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
        }

        # Konfiguration ohne Neustart neu laden (nach manueller Bearbeitung von config.json).
        if (Get-Command Import-MonitorConfig -ErrorAction SilentlyContinue) {
            $reload = $menu.Items.Add('Konfiguration neu laden')
            $reload.add_Click({
                try { Import-MonitorConfig -State $State | Out-Null; Update-Tray -State $State -Force }
                catch { Write-Log -Level ERROR -Message "Tray (Konfiguration neu laden): $($_.Exception.Message)" }
            }.GetNewClosure())
        }

        # Ordner direkt öffnen (Aufnahmen bzw. Logs).
        $openRec = $menu.Items.Add("$($script:Sym.Folder) Aufnahme-Ordner öffnen")
        $openRec.add_Click({
            try {
                $dir = [string]$State.Config.OutputDirectory
                if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
                if ($dir) { Invoke-Item -LiteralPath $dir }
            }
            catch { Write-Log -Level ERROR -Message "Tray (Aufnahme-Ordner): $($_.Exception.Message)" }
        }.GetNewClosure())
        $openLog = $menu.Items.Add("$($script:Sym.Folder) Log-Ordner öffnen")
        $openLog.add_Click({
            try {
                $dir = [string]$State.LogPath
                if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
                if ($dir) { Invoke-Item -LiteralPath $dir }
            }
            catch { Write-Log -Level ERROR -Message "Tray (Log-Ordner): $($_.Exception.Message)" }
        }.GetNewClosure())

        # yt-dlp über scoop aktualisieren (Twitch ändert oft; yt-dlp muss aktuell bleiben).
        if (Get-Command Start-YtDlpUpdate -ErrorAction SilentlyContinue) {
            $upd = $menu.Items.Add("$($script:Sym.Down) yt-dlp aktualisieren")
            $upd.add_Click({
                try { Start-YtDlpUpdate -State $State | Out-Null }
                catch { Write-Log -Level ERROR -Message "Tray (yt-dlp aktualisieren): $($_.Exception.Message)" }
            }.GetNewClosure())
        }

        $stop = $menu.Items.Add("$($script:Sym.Stop) Monitoring beenden")
        $stop.add_Click({
            try { Stop-Monitor -State $State -StopRecordings $true }
            catch { Write-Log -Level ERROR -Message "Tray (Monitoring beenden): $($_.Exception.Message)" }
        }.GetNewClosure())

        $exit = $menu.Items.Add('Beenden (App)')
        $exit.add_Click({
            try { Stop-Monitor -State $State -StopRecordings $false }
            catch { Write-Log -Level ERROR -Message "Tray (Beenden): $($_.Exception.Message)" }
        }.GetNewClosure())
    }
    catch {
        Write-Log -Level ERROR -Message "Tray-Update fehlgeschlagen: $($_.Exception.Message)"
    }
}

function Set-TrayStatus {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][string]$Status)
    if ($State.Tray.NotifyIcon) { $State.Tray.NotifyIcon.Text = $Status.Substring(0, [Math]::Min(63, $Status.Length)) }
}

function Show-TrayBalloon {
    # Zentrale Balloon-Meldungen (Aufnahme, Download, Warnungen). Ohne Tray-Icon (NoTray) ein No-Op.
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][string]$Title, [string]$Text = '', [bool]$IsError = $false)
    try {
        $n = $State.Tray.NotifyIcon
        if (-not $n) { return }
        $icon = if ($IsError) { [System.Windows.Forms.ToolTipIcon]::Error } else { [System.Windows.Forms.ToolTipIcon]::Info }
        $n.ShowBalloonTip(6000, $Title, $Text, $icon)
    }
    catch { }
}

function Dispose-Tray {
    param([Parameter(Mandatory)][hashtable]$State)
    if ($State.Timers.Tray) { $State.Timers.Tray.Stop(); $State.Timers.Tray.Dispose(); $State.Timers.Tray = $null }
    if ($State.Tray.NotifyIcon) { $State.Tray.NotifyIcon.Visible = $false; $State.Tray.NotifyIcon.Dispose(); $State.Tray.NotifyIcon = $null }
    if ($State.Tray.ContextMenu) { $State.Tray.ContextMenu.Dispose(); $State.Tray.ContextMenu = $null }
    if ($State.Tray.BoldFont) { $State.Tray.BoldFont.Dispose(); $State.Tray.BoldFont = $null }
    $script:TraySignature = $null
}

Export-ModuleMember -Function Initialize-Tray, Update-Tray, Get-TraySignature, Set-TrayStatus, Dispose-Tray, Show-TrayBalloon, Format-Size
