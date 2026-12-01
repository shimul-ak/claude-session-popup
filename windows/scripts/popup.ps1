# Session Popup for Windows: the card stack (a small always-on-top WPF window).
#
#   popup.ps1             run the stack (one per user; started by the hook when needed)
#   popup.ps1 -Preview [<theme>]   sample cards in a theme; changes nothing
#
# Cards arrive as files in ~/.claude/session-popup/queue (written by hook.ps1).
# - newest on top, 3 shown, "+N more" shows the rest, "Clear all", one card per session
# - one click on a card opens that session; X closes it; the arrow expands it;
#   the clock snoozes it (10 minutes, 1 hour, tomorrow morning)
# - right-click a card or click ... for the menu: theme, pause, sound, snoozed cards,
#   reset position
# - drag the stack anywhere; its place is remembered
# - after a plugin update the stack hands its cards to the new version and closes
# Written for Windows PowerShell 5.1.
param(
    [switch]$Preview,
    [Parameter(Position = 0)][string]$PreviewTheme
)

. (Join-Path $PSScriptRoot 'lib.ps1')
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
Add-Type -Namespace SessionPopup -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
'@

# ---- one stack per user ---------------------------------------------------------------
$script:Mutex = $null
if (-not $Preview) {
    $mutexName = 'Local\SessionPopupHost'
    if ($env:SESSION_POPUP_DATA_DIR) { $mutexName += '-' + ($env:SESSION_POPUP_DATA_DIR -replace '[^A-Za-z0-9]', '') }
    $created = $false
    $script:Mutex = New-Object System.Threading.Mutex($true, $mutexName, [ref]$created)
    if (-not $created) { exit 0 }  # a stack is already running; it will read the queue
}

# ---- themes: the Claude colours are the Claude desktop app's own tokens ---------------
$script:ThemeTable = @{
    'purple'       = @{ card = '#3C3489'; border = '#3C3489'; title = '#EEEDFE'; body = '#CECBF6'; meta = '#AFA9EC'
        doneDot = '#AFA9EC'; doneIcon = '#3C3489'; askDot = '#FAC775'; askIcon = '#26215C'; askBody = '#FAC775'
        replyFill = '#534AB7'; replyText = '#EEEDFE'; appFill = '#26215C'; appText = '#EEEDFE'; pillFill = '#26215C'; pillText = '#CECBF6' }
    'claude-light' = @{ card = '#F9F9F7'; border = '#E1E0D9'; title = '#191919'; body = '#646463'; meta = '#858584'
        doneDot = '#D97757'; doneIcon = '#FFFFFF'; askDot = '#BA5B3C'; askIcon = '#FFFFFF'; askBody = '#BA5B3C'
        replyFill = '#D97757'; replyText = '#FFFFFF'; appFill = '#F0EFEC'; appText = '#191919'; pillFill = '#191919'; pillText = '#F9F9F7' }
    'claude-dark'  = @{ card = '#1F1F1F'; border = '#303030'; title = '#F0EFEC'; body = '#9F9F9F'; meta = '#797979'
        doneDot = '#D97757'; doneIcon = '#FFFFFF'; askDot = '#C86848'; askIcon = '#FFFFFF'; askBody = '#D97757'
        replyFill = '#D97757'; replyText = '#FFFFFF'; appFill = '#303030'; appText = '#F0EFEC'; pillFill = '#151515'; pillText = '#F0EFEC' }
    'claude-clay'  = @{ card = '#D97757'; border = '#D97757'; title = '#FFFFFF'; body = '#F9EBE6'; meta = '#F0C8BC'
        doneDot = '#FFFFFF'; doneIcon = '#D97757'; askDot = '#191919'; askIcon = '#FFFFFF'; askBody = '#FFFFFF'
        replyFill = '#BA5B3C'; replyText = '#FFFFFF'; appFill = '#C86848'; appText = '#FFFFFF'; pillFill = '#BA5B3C'; pillText = '#FFFFFF' }
}
$script:ColorMap = @{
    card = @('card'); border = @('border'); title = @('title'); text = @('body'); meta = @('meta')
    accent = @('doneDot', 'replyFill'); accentText = @('doneIcon', 'replyText'); approval = @('askDot', 'askBody')
    approvalText = @('askIcon'); button = @('appFill'); buttonText = @('appText'); pill = @('pillFill'); pillText = @('pillText')
}
$script:SoundFiles = @{ Notify = 'Windows Notify System Generic.wav'; Messaging = 'Windows Notify Messaging.wav'
    Calendar = 'Windows Notify Calendar.wav'; Email = 'Windows Notify Email.wav'; Ding = 'Windows Ding.wav'
    Chimes = 'chimes.wav'; Chord = 'chord.wav'; Tada = 'tada.wav' }

function Test-DarkMode {
    try {
        $v = Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme
        return ($v -eq 0)
    } catch { return $false }
}

function Get-ThemeName {
    if ($Preview -and $script:PreviewName) { return $script:PreviewName }
    $t = (Get-Config).theme
    if (-not $t) { $t = 'claude-auto' }
    return $t
}

function Resolve-Theme([string]$name) {
    $config = Get-Config
    $baseName = $name
    if ($name -eq 'custom') { $baseName = $config.base; if (-not $baseName) { $baseName = 'claude-auto' } }
    if ($baseName -eq 'claude-auto') { if (Test-DarkMode) { $baseName = 'claude-dark' } else { $baseName = 'claude-light' } }
    if (-not $script:ThemeTable.ContainsKey($baseName)) { $baseName = 'claude-light' }
    $t = $script:ThemeTable[$baseName].Clone()
    if ($name -eq 'custom' -and $config.colors) {
        $hasBorder = [bool]$config.colors.border
        foreach ($p in $config.colors.PSObject.Properties) {
            if (-not $script:ColorMap.ContainsKey($p.Name)) { continue }
            foreach ($slot in $script:ColorMap[$p.Name]) { $t[$slot] = [string]$p.Value }
            if ($p.Name -eq 'card' -and -not $hasBorder) { $t['border'] = [string]$p.Value }
        }
    }
    return $t
}

function Get-Brush([string]$hex) {
    try { return New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($hex)) }
    catch { return [Windows.Media.Brushes]::Gray }
}

# ---- state ----------------------------------------------------------------------------
$script:Cards = New-Object System.Collections.ArrayList
$script:ShowAll = $false
$script:LastSound = [DateTime]::MinValue
$script:EmptySince = $null
$script:TimeLabels = New-Object System.Collections.ArrayList
$script:PreviewName = $PreviewTheme
$script:Theme = Resolve-Theme (Get-ThemeName)
$script:WasPaused = (-not $Preview) -and (Test-Paused (Get-Config))
$script:HeldWhilePaused = $false
$script:LastTick = Get-Date
$script:StartedAt = Get-Date

function Test-IsPaused { return ((-not $Preview) -and (Test-Paused (Get-Config))) }

function Invoke-Sound([bool]$approval) {
    $now = Get-Date
    if (($now - $script:LastSound).TotalSeconds -lt 1.5) { return }
    $choice = (Get-Config).sound
    if ($choice -eq 'off') { return }
    if (-not $choice -or -not $script:SoundFiles.ContainsKey($choice)) { $choice = 'Notify' }
    if ($approval) { if ($choice -eq 'Messaging') { $choice = 'Notify' } else { $choice = 'Messaging' } }
    $file = Join-Path $env:WINDIR ('Media/' + $script:SoundFiles[$choice])
    if (Test-Path $file) {
        $script:LastSound = $now
        try { (New-Object System.Media.SoundPlayer $file).Play() } catch { }
    }
}

function Get-Ago([DateTime]$d) {
    $s = [int]((Get-Date) - $d).TotalSeconds
    if ($s -lt 60) { return 'now' }
    if ($s -lt 3600) { return ('{0}m' -f [int][Math]::Floor($s / 60)) }
    return ('{0}h' -f [int][Math]::Floor($s / 3600))
}

function Get-TomorrowMorning { return (Get-Date).Date.AddDays(1).AddHours(8) }

function Add-Card($item, [bool]$silent) {
    $existing = @($script:Cards | Where-Object { $_.id -eq [string]$item.id })
    foreach ($c in $existing) { $script:Cards.Remove($c) }
    $options = @()
    foreach ($o in @($item.options)) { if ($o -and $o.label) { $options += @{ label = [string]$o.label; reply = [bool]$o.reply } } }
    $added = Get-Date
    if ($item.added) { $added = [DateTimeOffset]::FromUnixTimeMilliseconds([long]([double]$item.added * 1000)).LocalDateTime }
    $snoozed = $null
    if ($item.snoozedUntil) { $snoozed = [DateTimeOffset]::FromUnixTimeMilliseconds([long]([double]$item.snoozedUntil * 1000)).LocalDateTime }
    $card = @{ id = [string]$item.id; kind = [string]$item.kind; title = [string]$item.title; body = [string]$item.body
        url = [string]$item.url; ask = [string]$item.ask; options = $options; added = $added; expanded = $false; snoozedUntil = $snoozed }
    if ($options.Count -gt 0) { $card.expanded = $true }  # a card with options shows them straight away (as on macOS 1.3.1)
    if ($item.handover) { [void]$script:Cards.Add($card) } else { $script:Cards.Insert(0, $card) }
    $script:EmptySince = $null
    if (-not $item.handover -and -not $silent) {
        if (Test-IsPaused) { $script:HeldWhilePaused = $true } else { Invoke-Sound ($card.kind -eq 'approval') }
    }
}

function Remove-Card([string]$id) {
    $hit = @($script:Cards | Where-Object { $_.id -eq $id })
    foreach ($c in $hit) { $script:Cards.Remove($c) }
    if ($Preview -and $script:Cards.Count -eq 0) { Stop-Popup }
    Update-View
}

function Stop-Popup {
    if ($script:Timer) { $script:Timer.Stop() }
    if ($script:Mutex) { try { $script:Mutex.ReleaseMutex() } catch { }; $script:Mutex.Dispose(); $script:Mutex = $null }
    $script:App.Shutdown()
}

# ---- actions ------------------------------------------------------------------------
function Open-Session($card) {
    if ($Preview) { return }
    $url = $card.url; if (-not $url) { $url = $script:FallbackUrl }
    try { Start-Process $url } catch { }
}

function Test-ClaudeInFront {
    $h = [SessionPopup.Native]::GetForegroundWindow()
    $procId = [uint32]0
    [void][SessionPopup.Native]::GetWindowThreadProcessId($h, [ref]$procId)
    try { return ((Get-Process -Id $procId).ProcessName -like 'Claude*') } catch { return $false }
}

function Send-Answer($card, [string]$text) {
    # Open the session and paste the answer into its message box; you press Enter.
    if ($Preview) { Remove-Card $card.id; return }
    $previous = $null
    try { $previous = Get-Clipboard -Raw } catch { }
    Set-Clipboard -Value $text
    Open-Session $card
    Remove-Card $card.id
    $t = New-Object Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(1300)
    $t.Tag = $previous
    $t.Add_Tick({
            param($sender, $e)
            $sender.Stop()
            if (Test-ClaudeInFront) { [System.Windows.Forms.SendKeys]::SendWait('^v') }
            $old = $sender.Tag
            $r = New-Object Windows.Threading.DispatcherTimer
            $r.Interval = [TimeSpan]::FromMilliseconds(700)
            $r.Tag = $old
            $r.Add_Tick({ param($s2, $e2) $s2.Stop(); if ($null -ne $s2.Tag) { Set-Clipboard -Value $s2.Tag } })
            $r.Start()
        })
    $t.Start()
}

function Set-Snooze([string]$id, $until) {
    foreach ($c in $script:Cards) { if ($c.id -eq $id) { $c.snoozedUntil = $until } }
    Update-View
}

function Set-PauseUntil($until) {
    $config = Get-Config
    if ($null -eq $until) { Set-ConfigValue $config 'pausedUntil' $null }
    elseif ($until -isnot [DateTime]) { Set-ConfigValue $config 'pausedUntil' -1 }  # "until I resume"
    else { Set-ConfigValue $config 'pausedUntil' ([DateTimeOffset]$until).ToUnixTimeSeconds() }
    Save-Config $config
    Sync-Settings
}

function Set-ThemeName([string]$name) {
    if ($Preview) { $script:PreviewName = $name }
    else { $config = Get-Config; Set-ConfigValue $config 'theme' $name; Save-Config $config }
    $script:Theme = Resolve-Theme $name
    Update-View
}

function Sync-Settings {
    $script:Theme = Resolve-Theme (Get-ThemeName)
    $nowPaused = Test-IsPaused
    $visible = @($script:Cards | Where-Object { $null -eq $_.snoozedUntil })
    if ($script:WasPaused -and -not $nowPaused -and $script:HeldWhilePaused -and $visible.Count -gt 0) { Invoke-Sound $false }
    if (-not $nowPaused) { $script:HeldWhilePaused = $false }
    $script:WasPaused = $nowPaused
    Update-View
}

# ---- menus ----------------------------------------------------------------------------
function New-MenuItem([string]$header, $tag, [scriptblock]$onClick, [bool]$checked = $false) {
    $m = New-Object Windows.Controls.MenuItem
    $m.Header = $header
    $m.Tag = $tag
    $m.IsChecked = $checked
    if ($onClick) { $m.Add_Click($onClick) }
    return $m
}

function New-StackMenu {
    $menu = New-Object Windows.Controls.ContextMenu
    $current = Get-ThemeName
    $themeMenu = New-MenuItem 'Theme' $null $null
    foreach ($n in $script:ThemeNames) {
        [void]$themeMenu.Items.Add((New-MenuItem $n $n { param($s, $e) Set-ThemeName $s.Tag } ($n -eq $current)))
    }
    if ((Get-Config).colors) {
        [void]$themeMenu.Items.Add((New-Object Windows.Controls.Separator))
        [void]$themeMenu.Items.Add((New-MenuItem 'Custom colours' 'custom' { param($s, $e) Set-ThemeName 'custom' } ($current -eq 'custom')))
    }
    [void]$menu.Items.Add($themeMenu)

    $config = Get-Config
    if (Test-Paused $config) {
        $label = 'Paused until you resume'
        if ([double]$config.pausedUntil -ne -1) {
            $label = 'Paused until ' + [DateTimeOffset]::FromUnixTimeSeconds([long]$config.pausedUntil).LocalDateTime.ToString('h:mm tt').ToLower()
        }
        $note = New-MenuItem $label $null $null; $note.IsEnabled = $false
        [void]$menu.Items.Add($note)
        [void]$menu.Items.Add((New-MenuItem 'Resume pop-ups' $null { Set-PauseUntil $null }))
    } else {
        $pause = New-MenuItem 'Pause pop-ups' $null $null
        [void]$pause.Items.Add((New-MenuItem 'For 30 minutes' $null { Set-PauseUntil ((Get-Date).AddMinutes(30)) }))
        [void]$pause.Items.Add((New-MenuItem 'For 1 hour' $null { Set-PauseUntil ((Get-Date).AddHours(1)) }))
        [void]$pause.Items.Add((New-MenuItem 'Until tomorrow morning' $null { Set-PauseUntil (Get-TomorrowMorning) }))
        [void]$pause.Items.Add((New-MenuItem 'Until I resume' $null { Set-PauseUntil -1 }))
        [void]$menu.Items.Add($pause)
    }

    $soundNow = $config.sound; if (-not $soundNow) { $soundNow = 'Notify' }
    $soundMenu = New-MenuItem 'Sound' $null $null
    [void]$soundMenu.Items.Add((New-MenuItem 'Off' 'off' { param($s, $e) $c = Get-Config; Set-ConfigValue $c 'sound' 'off'; Save-Config $c } ($soundNow -eq 'off')))
    [void]$soundMenu.Items.Add((New-Object Windows.Controls.Separator))
    foreach ($n in $script:SoundNames) {
        [void]$soundMenu.Items.Add((New-MenuItem $n $n {
                    param($s, $e)
                    $c = Get-Config; Set-ConfigValue $c 'sound' $s.Tag; Save-Config $c
                    $script:LastSound = [DateTime]::MinValue; Invoke-Sound $false
                } ($n -eq $soundNow)))
    }
    [void]$menu.Items.Add($soundMenu)

    $snoozed = @($script:Cards | Where-Object { $null -ne $_.snoozedUntil })
    if ($snoozed.Count -gt 0) {
        $sm = New-MenuItem ('Snoozed ({0})' -f $snoozed.Count) $null $null
        foreach ($c in $snoozed) {
            $label = $c.title + ': back ' + $c.snoozedUntil.ToString('h:mm tt').ToLower()
            [void]$sm.Items.Add((New-MenuItem $label $c.id { param($s, $e) Set-Snooze $s.Tag $null }))
        }
        [void]$menu.Items.Add($sm)
    }
    [void]$menu.Items.Add((New-Object Windows.Controls.Separator))
    [void]$menu.Items.Add((New-MenuItem 'Reset position' $null {
                Remove-Item -LiteralPath (Join-Path (Get-DataDir) 'position.json') -ErrorAction SilentlyContinue
                Update-View
            }))
    return $menu
}

function New-SnoozeMenu([string]$id) {
    $menu = New-Object Windows.Controls.ContextMenu
    $head = New-MenuItem 'Snooze' $null $null; $head.IsEnabled = $false
    [void]$menu.Items.Add($head)
    [void]$menu.Items.Add((New-MenuItem '10 minutes' $id { param($s, $e) Set-Snooze $s.Tag ((Get-Date).AddMinutes(10)) }))
    [void]$menu.Items.Add((New-MenuItem '1 hour' $id { param($s, $e) Set-Snooze $s.Tag ((Get-Date).AddHours(1)) }))
    [void]$menu.Items.Add((New-MenuItem 'Tomorrow morning' $id { param($s, $e) Set-Snooze $s.Tag (Get-TomorrowMorning) }))
    return $menu
}

# ---- drawing --------------------------------------------------------------------------
function New-Text([string]$text, [double]$size, [string]$color, [bool]$bold = $false) {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $text
    $t.FontSize = $size
    $t.Foreground = Get-Brush $color
    $t.TextWrapping = 'Wrap'
    $t.TextTrimming = 'CharacterEllipsis'
    if ($bold) { $t.FontWeight = 'SemiBold' }
    return $t
}

function New-IconButton([string]$glyph, [string]$tip, $tag, [scriptblock]$onPress) {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $glyph
    $t.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'
    $t.FontSize = 12
    $t.Foreground = Get-Brush $script:Theme.meta
    $t.Margin = '8,2,0,0'
    $t.Cursor = 'Hand'
    $t.ToolTip = $tip
    $t.Tag = $tag
    $t.Background = [Windows.Media.Brushes]::Transparent
    $t.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
    $t.Add_MouseLeftButtonUp($onPress)
    return $t
}

function New-Pill([string]$text, [scriptblock]$onPress, [string]$tip) {
    $b = New-Object Windows.Controls.Border
    $b.CornerRadius = 13
    $b.Background = Get-Brush $script:Theme.pillFill
    $b.Padding = '14,4,14,5'
    $b.Margin = '6,0,0,0'
    $b.Cursor = 'Hand'
    $b.ToolTip = $tip
    $b.Child = New-Text $text 12 $script:Theme.pillText $true
    $b.ContextMenu = New-StackMenu
    $b.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
    $b.Add_MouseLeftButtonUp($onPress)
    return $b
}

function New-CardView($card) {
    $t = $script:Theme
    $isApproval = ($card.kind -eq 'approval')
    $border = New-Object Windows.Controls.Border
    $border.CornerRadius = 12
    $border.Background = Get-Brush $t.card
    $border.BorderBrush = Get-Brush $t.border
    $border.BorderThickness = 1
    $border.Padding = '14,12,14,12'
    $border.Margin = '0,0,0,8'
    $border.Cursor = 'Hand'
    $border.Tag = $card.id
    $border.ContextMenu = New-StackMenu
    $border.Add_MouseLeftButtonDown({
            param($s, $e)
            # a press that moves the window is a drag; one that doesn't is a click
            $left = $script:Window.Left; $top = $script:Window.Top
            try { $script:Window.DragMove() } catch { }
            if ([Math]::Abs($script:Window.Left - $left) -lt 3 -and [Math]::Abs($script:Window.Top - $top) -lt 3) {
                $hit = @($script:Cards | Where-Object { $_.id -eq $s.Tag })
                if ($hit.Count) { Open-Session $hit[0]; Remove-Card $hit[0].id }
            } else { Save-Position }
        })

    $grid = New-Object Windows.Controls.Grid
    $c0 = New-Object Windows.Controls.ColumnDefinition; $c0.Width = '30'
    $c1 = New-Object Windows.Controls.ColumnDefinition; $c1.Width = '*'
    [void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1)

    $dot = New-Object Windows.Controls.Grid
    $dot.Width = 20; $dot.Height = 20; $dot.VerticalAlignment = 'Top'; $dot.HorizontalAlignment = 'Left'; $dot.Margin = '0,1,0,0'
    $circle = New-Object Windows.Shapes.Ellipse
    if ($isApproval) { $circle.Fill = Get-Brush $t.askDot } else { $circle.Fill = Get-Brush $t.doneDot }
    [void]$dot.Children.Add($circle)
    if ($isApproval) { $iconText = '!'; $iconColor = $t.askIcon } else { $iconText = [string][char]0x2713; $iconColor = $t.doneIcon }
    $icon = New-Text $iconText 12 $iconColor $true
    $icon.HorizontalAlignment = 'Center'; $icon.VerticalAlignment = 'Center'
    [void]$dot.Children.Add($icon)
    [Windows.Controls.Grid]::SetColumn($dot, 0)
    [void]$grid.Children.Add($dot)

    $content = New-Object Windows.Controls.StackPanel
    [Windows.Controls.Grid]::SetColumn($content, 1)
    [void]$grid.Children.Add($content)

    $header = New-Object Windows.Controls.DockPanel
    $buttons = New-Object Windows.Controls.StackPanel
    $buttons.Orientation = 'Horizontal'
    [Windows.Controls.DockPanel]::SetDock($buttons, 'Right')
    $when = New-Text (Get-Ago $card.added) 11 $t.meta
    $when.Margin = '6,2,0,0'
    [void]$script:TimeLabels.Add(@{ label = $when; added = $card.added })
    [void]$buttons.Children.Add($when)
    [void]$buttons.Children.Add((New-IconButton ([string][char]0xE823) 'Snooze' $card.id {
                param($s, $e)
                $m = New-SnoozeMenu $s.Tag; $m.PlacementTarget = $s; $m.IsOpen = $true; $e.Handled = $true
            }))
    $canExpand = (-not $isApproval) -or [bool]$card.ask
    if ($canExpand) {
        if ($card.expanded) { $glyph = [string][char]0xE70E; $tip = 'Show less' } else { $glyph = [string][char]0xE70D; $tip = 'Show the full reply' }
        [void]$buttons.Children.Add((New-IconButton $glyph $tip $card.id {
                    param($s, $e)
                    foreach ($c in $script:Cards) { if ($c.id -eq $s.Tag) { $c.expanded = -not $c.expanded } }
                    $e.Handled = $true; Update-View
                }))
    }
    [void]$buttons.Children.Add((New-IconButton ([string][char]0xE711) 'Close' $card.id { param($s, $e) $e.Handled = $true; Remove-Card $s.Tag }))
    [void]$header.Children.Add($buttons)
    $title = New-Text $card.title 13 $t.title $true
    $title.TextWrapping = 'NoWrap'
    [void]$header.Children.Add($title)
    [void]$content.Children.Add($header)

    if ($isApproval) { $bodyColor = $t.askBody } else { $bodyColor = $t.body }
    $body = New-Text $card.body 12 $bodyColor
    $body.Margin = '0,4,0,0'
    $body.LineHeight = 17
    $body.LineStackingStrategy = 'BlockLineHeight'
    if ($card.expanded) { $body.MaxHeight = 260 } else { $body.MaxHeight = 34 }
    [void]$content.Children.Add($body)

    if ($card.ask) {
        if ($card.expanded) {
            $ask = New-Text $card.ask 12 $t.title $true
            $ask.Margin = '0,10,0,6'
            [void]$content.Children.Add($ask)
            $wrap = New-Object Windows.Controls.WrapPanel
            foreach ($opt in $card.options) {
                $b = New-Object Windows.Controls.Border
                $b.CornerRadius = 12; $b.Padding = '11,4,11,5'; $b.Margin = '0,0,6,6'; $b.Cursor = 'Hand'
                if ($opt.reply) { $b.Background = Get-Brush $t.replyFill; $fg = $t.replyText; $b.ToolTip = 'Open the session with this answer in the message box' }
                else {
                    $b.Background = Get-Brush $t.appFill; $fg = $t.appText
                    if ($isApproval) { $b.ToolTip = 'Open the session to choose this there' } else { $b.ToolTip = 'Open the session to use this button there' }
                }
                $b.Child = New-Text $opt.label 12 $fg $true
                $b.Tag = @{ id = $card.id; label = $opt.label; reply = $opt.reply }
                $b.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
                $b.Add_MouseLeftButtonUp({
                        param($s, $e)
                        $e.Handled = $true
                        $hit = @($script:Cards | Where-Object { $_.id -eq $s.Tag.id })
                        if (-not $hit.Count) { return }
                        if ($s.Tag.reply) { Send-Answer $hit[0] $s.Tag.label } else { Open-Session $hit[0]; Remove-Card $hit[0].id }
                    })
                [void]$wrap.Children.Add($b)
            }
            [void]$content.Children.Add($wrap)
        } else {
            $hint = New-Text ('Waiting on your answer ' + [char]0x00B7 + ' open the arrow for the options') 11 $t.meta $true
            $hint.Margin = '0,6,0,0'
            [void]$content.Children.Add($hint)
        }
    }
    $border.Child = $grid
    return $border
}

function Save-Position {
    if ($Preview) { return }
    $o = @{ right = $script:Window.Left + $script:Window.ActualWidth; top = $script:Window.Top }
    [IO.File]::WriteAllText((Join-Path (Get-DataDir) 'position.json'), ($o | ConvertTo-Json))
}

function Update-View {
    $root = $script:Root
    $root.Children.Clear()
    $script:TimeLabels.Clear()
    $visible = @($script:Cards | Where-Object { $null -eq $_.snoozedUntil })
    if ($visible.Count -eq 0 -or (Test-IsPaused)) { $script:Window.Hide(); return }
    $area = [System.Windows.SystemParameters]::WorkArea
    $limit = 3; if ($script:ShowAll) { $limit = 1000 }
    $shown = 0
    foreach ($c in $visible) {
        if ($shown -ge $limit) { break }
        [void]$root.Children.Add((New-CardView $c))
        $shown++
        $root.Measure([Windows.Size]::new(360, [double]::PositiveInfinity))
        if ($root.DesiredSize.Height -gt ($area.Height - 80) -and $shown -gt 1) {
            $root.Children.RemoveAt($root.Children.Count - 1); $shown--; break
        }
    }
    $hidden = $visible.Count - $shown

    $pills = New-Object Windows.Controls.StackPanel
    $pills.Orientation = 'Horizontal'
    $pills.HorizontalAlignment = 'Right'
    if ($hidden -gt 0) {
        [void]$pills.Children.Add((New-Pill ('+{0} more waiting' -f $hidden) { param($s, $e) $script:ShowAll = $true; Update-View } ''))
    } elseif ($script:ShowAll -and $visible.Count -gt 3) {
        [void]$pills.Children.Add((New-Pill 'Show less' { param($s, $e) $script:ShowAll = $false; Update-View } ''))
    }
    if ($visible.Count -gt 1) {
        [void]$pills.Children.Add((New-Pill 'Clear all' {
                    param($s, $e)
                    $keep = @($script:Cards | Where-Object { $null -ne $_.snoozedUntil })  # snoozed cards still come back
                    $script:Cards.Clear(); foreach ($k in $keep) { [void]$script:Cards.Add($k) }
                    $script:ShowAll = $false
                    if ($Preview) { Stop-Popup } else { Update-View }
                } ''))
    }
    [void]$pills.Children.Add((New-Pill ([string][char]0x22EF) {
                param($s, $e)
                $m = New-StackMenu; $m.PlacementTarget = $s; $m.IsOpen = $true
            } 'Theme, pause, sound and more'))
    [void]$root.Children.Add($pills)

    # keep the stack's top-right corner where it was dragged to, inside the screen
    $right = $area.Right - 16; $top = $area.Top + 16
    $posFile = Join-Path (Get-DataDir) 'position.json'
    if (-not $Preview -and (Test-Path $posFile)) {
        $p = Read-Json ([IO.File]::ReadAllText($posFile))
        if ($p) { $right = [double]$p.right; $top = [double]$p.top }
    }
    $right = [Math]::Min([Math]::Max($right, $area.Left + 360), $area.Right)
    $top = [Math]::Min([Math]::Max($top, $area.Top), $area.Bottom - 120)
    $script:Window.Left = $right - 360
    $script:Window.Top = $top
    if (-not $script:Window.IsVisible) { $script:Window.Show() }
}

# ---- the queue, timers and updates -------------------------------------------------------
function Read-Queue {
    $dir = Get-QueueDir
    $files = @(Get-ChildItem -Path $dir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($files.Count -eq 0) { return }
    $changed = $false
    foreach ($f in $files) {
        $item = $null
        try { $item = Read-Json ([IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)) } catch { }
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
        if (-not $item) { continue }
        switch ([string]$item.op) {
            'add' { Add-Card $item $false; $changed = $true }
            'remove' { $hit = @($script:Cards | Where-Object { $_.id -eq [string]$item.id }); foreach ($c in $hit) { $script:Cards.Remove($c) }; $changed = $true }
            'reload' { Sync-Settings }
        }
    }
    if ($changed) { Update-View }
}

function Invoke-Tick {
    $now = Get-Date
    $woke = $false
    foreach ($c in $script:Cards) { if ($null -ne $c.snoozedUntil -and $c.snoozedUntil -le $now) { $c.snoozedUntil = $null; $woke = $true } }
    if ($woke) { if (Test-IsPaused) { $script:HeldWhilePaused = $true } else { Invoke-Sound $false } }
    if ($script:Cards.Count -eq 0) {
        if ($null -eq $script:EmptySince) { $script:EmptySince = $now }
        if (-not $Preview -and ($now - $script:EmptySince).TotalMinutes -gt 5) { Stop-Popup }
        return
    }
    if (-not $Preview -and (Invoke-HandOverIfUpdated)) { return }
    if ($woke -or ((Test-IsPaused) -ne $script:WasPaused)) { Sync-Settings; return }
    foreach ($l in $script:TimeLabels) { $l.label.Text = Get-Ago $l.added }
}

function Invoke-HandOverIfUpdated {
    # After a plugin update the newest version takes the stack and its cards.
    $newest = Get-NewestInstall
    if (-not $newest) { return $false }
    $script:Timer.Stop()
    foreach ($c in $script:Cards) {
        $item = @{ op = 'add'; handover = $true; kind = $c.kind; id = $c.id; title = $c.title; body = $c.body; url = $c.url
            ask = $c.ask; options = @($c.options | ForEach-Object { @{ label = $_.label; reply = $_.reply } })
            added = ([DateTimeOffset]$c.added).ToUnixTimeMilliseconds() / 1000 }
        if ($null -ne $c.snoozedUntil) { $item.snoozedUntil = ([DateTimeOffset]$c.snoozedUntil).ToUnixTimeMilliseconds() / 1000 }
        Send-QueueItem $item -NoStart
    }
    if ($script:Mutex) { try { $script:Mutex.ReleaseMutex() } catch { }; $script:Mutex.Dispose(); $script:Mutex = $null }
    $popup = Join-Path $newest 'scripts/popup.ps1'
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"' + $popup + '"'))
    $script:App.Shutdown()
    return $true
}

# ---- start ------------------------------------------------------------------------------
$script:App = New-Object Windows.Application
$script:App.ShutdownMode = 'OnExplicitShutdown'
$script:Window = New-Object Windows.Window
$w = $script:Window
$w.WindowStyle = 'None'; $w.AllowsTransparency = $true; $w.Background = [Windows.Media.Brushes]::Transparent
$w.Topmost = $true; $w.ShowInTaskbar = $false; $w.ShowActivated = $false; $w.ResizeMode = 'NoResize'
$w.Width = 360; $w.SizeToContent = 'Height'
$w.FontFamily = New-Object Windows.Media.FontFamily 'Segoe UI'
$script:Root = New-Object Windows.Controls.StackPanel
$w.Content = $script:Root

$script:Timer = New-Object Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:Timer.Add_Tick({
        Read-Queue
        if (((Get-Date) - $script:LastTick).TotalSeconds -ge 15) { $script:LastTick = Get-Date; Invoke-Tick }
    })

if ($Preview) {
    if (-not $script:PreviewName) { $script:PreviewName = Get-ThemeName }
    $script:Theme = Resolve-Theme $script:PreviewName
    $samples = @(
        @{ kind = 'done'; id = 'preview-3'; title = 'Weekly report'; body = 'The weekly report is in reports/weekly. Spend is up 4% and cost per lead is down 6% on last week.' },
        @{ kind = 'approval'; id = 'preview-2'; title = 'Data accuracy check'; body = 'Wants to run: Compare last week''s spend with the CRM' },
        @{ kind = 'done'; id = 'preview-1'; title = ('Theme preview: ' + $script:PreviewName)
            body = 'This is how a finished session looks. Right-click or use the ... pill to switch themes here; real cards open their session.'
            ask = 'Use this theme for your pop-ups?'; options = @(@{ label = 'Yes, use it'; reply = $true }, @{ label = 'Not now'; reply = $true }, @{ label = 'Commit'; reply = $false }) }
    )
    foreach ($s in $samples) { Add-Card ([pscustomobject]$s) $true }
    foreach ($c in $script:Cards) { if ($c.id -eq 'preview-1') { $c.expanded = $true } }
    $close = New-Object Windows.Threading.DispatcherTimer
    $close.Interval = [TimeSpan]::FromSeconds(90)
    $close.Add_Tick({ Stop-Popup })
    $close.Start()
    Update-View
} else {
    $script:Timer.Start()
    Read-Queue
}
[void]$script:App.Run()
