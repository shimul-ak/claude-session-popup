# Session Popup for Windows: hook entry point and settings commands.
#
# As a hook (the event's JSON on stdin):
#   Stop             -> a card when a session is really waiting for you
#   Notification     -> a card for a question or approval request
#   UserPromptSubmit -> clear that session's card: you're already answering it
# The hook saves the event and returns at once; a hidden worker does the reading.
#
# Commands:
#   hook.ps1 -Themes                      list themes and current settings
#   hook.ps1 -Theme <name>                save the theme and show a preview
#   hook.ps1 -Preview [<name>]            show a preview without saving
#   hook.ps1 -Colors '<json>' [-Base <theme>]   your own colours over a base theme
#   hook.ps1 -ResetColors                 forget your own colours
#   hook.ps1 -Pause 30m|1h|2h|tomorrow|resume-only|off
#   hook.ps1 -Sound <name>|off            Notify, Messaging, Calendar, Email, Ding, Chimes, Chord, Tada
#   hook.ps1 -Scheduled on|off            cards for scheduled-task runs (off by default)
param(
    [string]$EventFile,
    [switch]$Themes,
    [string]$Theme,
    [switch]$Preview,
    [string]$Colors,
    [string]$Base,
    [switch]$ResetColors,
    [string]$Pause,
    [string]$Sound,
    [string]$Scheduled
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib.ps1')

function Write-Settings($config) {
    $t = $config.theme; if (-not $t) { $t = 'claude-auto' }
    if ($t -eq 'custom') { $b = $config.base; if (-not $b) { $b = 'claude-auto' }; $t += " (on $b)" }
    "Theme: $t"
    if ($config.colors) {
        $pairs = @($config.colors.PSObject.Properties | ForEach-Object { $_.Name + ' ' + $_.Value })
        'Your colours: ' + ($pairs -join ', ')
    }
    $s = $config.sound; if (-not $s) { $s = 'Notify' }
    "Sound: $s"
    $sched = 'off'; if ($config.scheduledTasks) { $sched = 'on' }
    "Scheduled-task cards: $sched"
    $until = $config.pausedUntil
    if ($null -ne $until -and [double]$until -eq -1) { 'Paused until you resume' }
    elseif ($null -ne $until -and [double]$until -gt (Get-UnixNow)) {
        'Paused until ' + [DateTimeOffset]::FromUnixTimeSeconds([long]$until).LocalDateTime.ToString('ddd h:mm tt').ToLower()
    } else { 'Not paused' }
}

function Show-Preview([string]$name) {
    if ($env:SESSION_POPUP_NO_HOST) { return }  # tests: never start the window
    $popup = Join-Path $script:PluginRoot 'scripts/popup.ps1'
    $args2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"' + $popup + '"'), '-Preview')
    if ($name) { $args2 += $name }
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList $args2
}

function Invoke-Worker([string]$file) {
    $data = Read-Json ([IO.File]::ReadAllText($file, [Text.Encoding]::UTF8))
    Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    if (-not $data) { return }
    $evt = [string]$data.hook_event_name
    $sid = [string]$data.session_id
    $path = [string]$data.transcript_path
    if ($evt -eq 'UserPromptSubmit') { if ($sid) { Send-QueueItem @{ op = 'remove'; id = $sid } -NoStart }; return }
    if ($evt -eq 'SessionStart') { return }
    if (-not $sid) { return }  # every real hook event names its session
    $config = Get-Config
    $app = Get-AppSession $sid
    if ($app.record -and $app.record.scheduledTaskId -and -not $config.scheduledTasks) { return }  # ran by itself
    $link = Get-SessionLink $app
    if ($evt -eq 'Notification') {
        $message = [string]$data.message
        if ($message.ToLower().Contains('waiting for your input')) { return }  # the Stop card says this
        $name = ''
        try { $name = (Read-Session $path $sid).name } catch { }
        $text = Get-CardText $app $name '' ''
        $card = Get-ApprovalCard $path $message
        $title = $text.title; if (-not $title) { $title = 'Claude needs you' }
        Send-QueueItem @{ op = 'add'; kind = 'approval'; id = $sid; title = $title; body = $card.body;
            url = $link; ask = $card.ask; options = @($card.options) }
        return
    }
    try { if ((Get-PendingBackground $path) -gt 0) { return } } catch { }
    $s = @{ name = ''; reply = ''; ask = ''; options = @(); latest = '' }
    try { $s = Read-Session $path $sid } catch { }
    $text = Get-CardText $app $s.name $s.reply $s.latest
    $title = $text.title; if (-not $title) { $title = 'A Claude session finished' }
    $body = $text.body; if (-not $body) { $body = 'Ready for your reply.' }
    Send-QueueItem @{ op = 'add'; kind = 'done'; id = $sid; title = $title; body = $body; url = $link;
        ask = $s.ask; options = @($s.options) }
}

# ---- worker: does the reading for one saved event ------------------------------------
if ($EventFile) { Invoke-Worker $EventFile; exit 0 }

# ---- settings commands ------------------------------------------------------------------
$config = Get-Config
if ($Themes) {
    $current = $config.theme; if (-not $current) { $current = 'claude-auto' }
    $all = @($script:ThemeNames); if ($config.colors) { $all += 'custom' }
    foreach ($t in $all) { if ($t -eq $current) { "* $t" } else { "  $t" } }
    ''
    Write-Settings $config
    exit 0
}
if ($Theme -or $Preview) {
    $valid = @($script:ThemeNames); if ($config.colors) { $valid += 'custom' }
    if ($Theme -and $valid -notcontains $Theme) { "Unknown theme '$Theme'. Choose one of: " + ($valid -join ', '); exit 1 }
    if ($Theme -and -not $Preview) { Set-ConfigValue $config 'theme' $Theme; Save-Config $config; "Theme set to $Theme." }
    Show-Preview $Theme
    exit 0
}
if ($Colors) {
    $c = Read-Json $Colors
    if (-not $c) { "Give the colours as JSON, e.g. '{""card"": ""#2A1F3D"", ""accent"": ""#D97757""}'"; exit 1 }
    $bad = @()
    foreach ($p in $c.PSObject.Properties) {
        if ($script:ColorKeys -notcontains $p.Name -or [string]$p.Value -notmatch '^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$') { $bad += $p.Name }
    }
    if ($bad.Count) { 'Not understood: ' + ($bad -join ', ') + '. Colour names: ' + ($script:ColorKeys -join ', ') + '. Values: #RRGGBB.'; exit 1 }
    $existing = $config.colors; if (-not $existing) { $existing = [pscustomobject]@{} }
    foreach ($p in $c.PSObject.Properties) {
        $v = [string]$p.Value; if (-not $v.StartsWith('#')) { $v = '#' + $v }
        Set-ConfigValue $existing $p.Name $v
    }
    Set-ConfigValue $config 'colors' $existing
    if ($Base) {
        if ($script:ThemeNames -notcontains $Base) { "Unknown base theme '$Base'."; exit 1 }
        Set-ConfigValue $config 'base' $Base
    }
    Set-ConfigValue $config 'theme' 'custom'
    Save-Config $config
    Write-Settings $config
    Show-Preview 'custom'
    exit 0
}
if ($ResetColors) {
    Set-ConfigValue $config 'colors' $null; Set-ConfigValue $config 'base' $null
    if ($config.theme -eq 'custom') { Set-ConfigValue $config 'theme' 'claude-auto' }
    Save-Config $config; Write-Settings $config; exit 0
}
if ($Pause) {
    $now = Get-Date
    if (@('off', 'resume') -contains $Pause) { Set-ConfigValue $config 'pausedUntil' $null }
    elseif ($Pause -match '^(\d+)\s*(m|min|mins|minutes|h|hr|hrs|hours)$') {
        $n = [int]$Matches[1]; if ($Matches[2].StartsWith('h')) { $n = $n * 60 }
        Set-ConfigValue $config 'pausedUntil' ([DateTimeOffset]$now.AddMinutes($n)).ToUnixTimeSeconds()
    } elseif ($Pause -eq 'tomorrow') {
        Set-ConfigValue $config 'pausedUntil' ([DateTimeOffset]$now.Date.AddDays(1).AddHours(8)).ToUnixTimeSeconds()
    } elseif (@('resume-only', 'until-resume', 'indefinite') -contains $Pause) {
        Set-ConfigValue $config 'pausedUntil' -1
    } else { 'Say how long: 30m, 1h, 2h, tomorrow, resume-only, or off.'; exit 1 }
    Save-Config $config; Write-Settings $config; exit 0
}
if ($Sound) {
    if ($Sound -eq 'off') { $name = 'off' }
    else {
        $name = $script:SoundNames | Where-Object { $_ -ieq $Sound } | Select-Object -First 1
        if (-not $name) { 'Choose off or one of: ' + ($script:SoundNames -join ', '); exit 1 }
    }
    Set-ConfigValue $config 'sound' $name; Save-Config $config; Write-Settings $config; exit 0
}
if ($Scheduled) {
    if (@('on', 'off') -notcontains $Scheduled) { 'Say on or off.'; exit 1 }
    Set-ConfigValue $config 'scheduledTasks' ($Scheduled -eq 'on'); Save-Config $config; Write-Settings $config; exit 0
}

# ---- hook: save the event and let a hidden worker (newest installed version) read it ----
$raw = [Console]::In.ReadToEnd()
$events = Join-Path (Get-DataDir) 'events'
if (-not (Test-Path $events)) { New-Item -ItemType Directory -Path $events -Force | Out-Null }
$file = Join-Path $events ('{0:D19}.json' -f [DateTime]::UtcNow.Ticks)
[IO.File]::WriteAllText($file, $raw, [Text.Encoding]::UTF8)
$target = Get-NewestInstall
if (-not $target) { $target = $script:PluginRoot }
$worker = Join-Path $target 'scripts/hook.ps1'
if ($env:SESSION_POPUP_INLINE) { & $worker -EventFile $file; exit 0 }  # tests
Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $worker + '"'), '-EventFile', ('"' + $file + '"'))
exit 0
