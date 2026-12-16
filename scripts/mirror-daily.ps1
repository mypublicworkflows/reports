#Requires -Version 5.1
# Runs mirror-remote.ps1 -All unattended: connects OpenVPN Connect first when it is off, and disconnects it
# afterwards only if it was this script that connected it.
# Meant for a Windows scheduled task.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$VpnProfileId,   # from: OpenVPNConnect.exe --list-profiles
    [string]$OpenVpn = 'C:\Program Files\OpenVPN Connect\OpenVPNConnect.exe',
    [string]$ConfigPath = (Join-Path $env:LOCALAPPDATA 'MirrorRemote\profiles.json'),
    [string]$LogPath = (Join-Path $env:LOCALAPPDATA 'MirrorRemote\daily.log')
)

$ErrorActionPreference = 'Stop'

function Write-Log([string]$Text) {
    Add-Content -LiteralPath $LogPath -Encoding UTF8 -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Text"
}

# Without the VPN the server can still answer, but only with 403.
function Test-Server {
    $status = & curl.exe --silent --output NUL --max-time 8 --write-out '%{http_code}' "https://$server/"
    return $status -notin '000', '403'
}

function Show-Notice([string]$Title, [string]$Text) {
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent('ToastText02')
        $lines = $xml.GetElementsByTagName('text')
        [void]$lines.Item(0).AppendChild($xml.CreateTextNode($Title))
        [void]$lines.Item(1).AppendChild($xml.CreateTextNode($Text))
        $app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($app).Show(
            [Windows.UI.Notifications.ToastNotification]::new($xml))
    } catch { Write-Log "Notification failed: $($_.Exception.Message)" }
}

if ((Test-Path -LiteralPath $LogPath) -and (Get-Item -LiteralPath $LogPath).Length -gt 1MB) {
    Move-Item -LiteralPath $LogPath -Destination "$LogPath.old" -Force
}

$connected = $false
$code = 1
try {
    Write-Log 'Started.'
    $profiles = @((Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json))
    $server = ([uri]$profiles[0].destination).Host

    if (Test-Server) {
        Write-Log 'The VPN is already on.'
    } else {
        Write-Log 'The VPN is off: connecting it.'
        Start-Process -FilePath $OpenVpn -ArgumentList "--connect-shortcut=$VpnProfileId", '--minimize'
        $connected = $true
        $until = (Get-Date).AddMinutes(2)
        while (!(Test-Server)) {
            if ((Get-Date) -gt $until) { throw 'The VPN did not connect within 2 minutes.' }
            Start-Sleep -Seconds 3
        }
        Write-Log 'The VPN is connected.'
    }

    $env:GIT_TERMINAL_PROMPT = '0'
    $env:GCM_INTERACTIVE = 'never'
    $env:GIT_HTTP_LOW_SPEED_LIMIT = '500'   # give up on a transfer that stays under 500 bytes a second for 3 minutes
    $env:GIT_HTTP_LOW_SPEED_TIME = '180'
    $script = Join-Path $PSScriptRoot 'mirror-remote.ps1'
    foreach ($attempt in 1, 2) {
        # Its own process, with cmd redirecting: in Windows PowerShell, redirecting Git's progress output stops a script.
        & cmd.exe /d /c "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`" -All >> `"$LogPath`" 2>&1"
        $code = $LASTEXITCODE
        if ($code -eq 0) { break }
        if ($attempt -eq 1) {
            Write-Log 'Some repositories failed: trying once more.'
            Start-Sleep -Seconds 30
        }
    }
    if ($code -ne 0) { throw 'One or more repositories were not mirrored.' }
    Write-Log 'All repositories are mirrored.'
} catch {
    Write-Log "FAILED: $($_.Exception.Message)"
    Show-Notice 'Repository mirror failed' "$($_.Exception.Message) See $LogPath"
} finally {
    if ($connected) {
        Start-Process -FilePath $OpenVpn -ArgumentList "--disconnect-shortcut=$VpnProfileId", '--minimize'
        Write-Log 'Disconnected the VPN, which was off before.'
    }
}
exit $code
