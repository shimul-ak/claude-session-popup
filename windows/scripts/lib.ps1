# Session Popup for Windows: shared logic (reading sessions, settings, the card queue).
# Written for Windows PowerShell 5.1, which every Windows PC has; it also runs on PowerShell 7.
# Mirrors scripts/session-popup.py from the macOS plugin.

$script:PluginRoot = Split-Path -Parent $PSScriptRoot
$script:ThemeNames = @('purple', 'claude-light', 'claude-dark', 'claude-clay', 'claude-auto')
$script:ColorKeys = @('card', 'border', 'title', 'text', 'meta', 'accent', 'accentText', 'approval',
    'approvalText', 'button', 'buttonText', 'pill', 'pillText')
$script:SoundNames = @('Notify', 'Messaging', 'Calendar', 'Email', 'Ding', 'Chimes', 'Chord', 'Tada')
$script:FallbackUrl = 'claude://code/needs-input?source=desktop_action'
$script:MaxAgeHours = 2

function Get-DataDir {
    if ($env:SESSION_POPUP_DATA_DIR) { $dir = $env:SESSION_POPUP_DATA_DIR }
    else { $dir = Join-Path (Join-Path $HOME '.claude') 'session-popup' }
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return $dir
}

function Get-SessionsDir {
    # The Claude desktop app keeps one record per session in <app data>\Claude\claude-code-sessions
    if ($env:SESSION_POPUP_SESSIONS_DIR) { return $env:SESSION_POPUP_SESSIONS_DIR }
    $candidates = @()
    if ($env:APPDATA) { $candidates += (Join-Path $env:APPDATA 'Claude/claude-code-sessions') }
    if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Claude/claude-code-sessions') }
    $candidates += (Join-Path $HOME 'Library/Application Support/Claude/claude-code-sessions')  # for tests on a Mac
    foreach ($c in $candidates) { if (Test-Path $c) { return $c } }
    return $null
}

function Read-Json([string]$text) {
    try { return ($text | ConvertFrom-Json) } catch { return $null }
}

function Get-Config {
    $path = Join-Path (Get-DataDir) 'config.json'
    if (Test-Path $path) {
        $c = Read-Json ([IO.File]::ReadAllText($path))
        if ($c) { return $c }
    }
    return [pscustomobject]@{}
}

function Set-ConfigValue($config, [string]$name, $value) {
    if ($null -eq $value) {
        $config.PSObject.Properties.Remove($name)
    } elseif ($config.PSObject.Properties[$name]) {
        $config.$name = $value
    } else {
        $config | Add-Member -NotePropertyName $name -NotePropertyValue $value
    }
}

function Save-Config($config) {
    $path = Join-Path (Get-DataDir) 'config.json'
    [IO.File]::WriteAllText($path, ($config | ConvertTo-Json -Depth 5))
    Send-QueueItem @{ op = 'reload' } -NoStart
}

function Get-UnixNow { return [double]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) / 1000 }

function Test-Paused($config) {
    $until = $config.pausedUntil
    if ($null -eq $until) { return $false }
    if ([double]$until -eq -1) { return $true }
    return ([double]$until -gt (Get-UnixNow))
}

# ---- reading the session ---------------------------------------------------------
function Get-TranscriptLines([string]$path) {
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return @() }
    return [IO.File]::ReadLines($path, [Text.Encoding]::UTF8)
}

function ConvertTo-Utc($stamp) {
    # PowerShell 7 reads ISO timestamps as dates; 5.1 keeps them as text. Handle both.
    if ($stamp -is [DateTime]) {
        if ($stamp.Kind -eq 'Local') { return [DateTimeOffset]$stamp.ToUniversalTime() }
        return [DateTimeOffset]([DateTime]::SpecifyKind($stamp, 'Utc'))
    }
    $when = [DateTimeOffset]::MinValue
    if ($stamp -and [DateTimeOffset]::TryParse([string]$stamp, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$when)) { return $when }
    return $null
}

function Get-PendingBackground([string]$path) {
    # Background commands and agents this session started that have not reported back.
    $cutoff = [DateTimeOffset]::UtcNow.AddHours(-$script:MaxAgeHours)
    $launched = @{}
    $done = @{}
    foreach ($line in (Get-TranscriptLines $path)) {
        if ($line.IndexOf('toolUseResult') -lt 0 -and $line.IndexOf('<task-id>') -lt 0) { continue }
        $entry = Read-Json $line
        if (-not $entry) { continue }
        $r = $entry.toolUseResult
        # only a single result object can launch background work; asking a list for a
        # property would collect blanks from every item (PowerShell member enumeration)
        if ($r -is [pscustomobject]) {
            $id = $r.backgroundTaskId
            if (-not $id -and $r.status -eq 'async_launched') { $id = $r.agentId }
            if ($id -is [string] -and $id) { $launched[$id] = $entry.timestamp }
        }
        if ($line.IndexOf('<task-notification>') -ge 0) {
            foreach ($m in [regex]::Matches($line, '<task-id>([A-Za-z0-9_-]+)</task-id>')) { $done[$m.Groups[1].Value] = $true }
        }
    }
    $running = 0
    foreach ($id in $launched.Keys) {
        if ($done.ContainsKey($id)) { continue }
        $when = ConvertTo-Utc $launched[$id]
        if ($null -ne $when -and $when -lt $cutoff) { continue }
        $running++
    }
    return $running
}

function Get-PromptText($entry) {
    # What the user typed, if this entry is one of their prompts; else $null.
    if ($entry.type -ne 'user' -or $entry.isSidechain) { return $null }
    $content = $entry.message.content
    $parts = @()
    if ($content -is [string]) { $parts = @($content) }
    elseif ($content) {
        foreach ($p in $content) {
            if ($p.type -eq 'tool_result') { return $null }
            if ($p.type -eq 'text') { $parts += [string]$p.text }
        }
    }
    $words = @()
    foreach ($part in $parts) {
        $t = $part.Trim()
        if (-not $t -or $t.StartsWith('<system-reminder>') -or $t.StartsWith('<task-notification>') -or
            $t.StartsWith('<command-') -or $t.StartsWith('<local-command')) { continue }
        $t = $t.Replace('<!-- attach -->', '')
        $kept = @($t -split "`r?`n" | Where-Object { -not $_.StartsWith('>') })
        $t = ($kept -join "`n").Trim()
        if ($t) { $words += $t }
    }
    if ($words.Count -eq 0) { return $null }
    return ($words -join ' ')
}

function Read-Session([string]$path, [string]$sessionId) {
    $name = ''; $reply = ''; $ask = ''; $options = @(); $latest = ''
    foreach ($line in (Get-TranscriptLines $path)) {
        if ($line.IndexOf('"custom-title"') -ge 0 -or $line.IndexOf('"agent-name"') -ge 0) {
            $e = Read-Json $line
            if ($e) {
                if ($e.customTitle) { $name = [string]$e.customTitle }
                elseif ($e.agentName) { $name = [string]$e.agentName }
            }
            continue
        }
        if ($line.IndexOf('"type":"user"') -ge 0) {
            $e = Read-Json $line
            if (-not $e) { continue }
            $text = Get-PromptText $e
            if ($text) {
                $ask = ''; $options = @()  # a new prompt: older buttons are stale
                if (-not $sessionId -or -not $e.sessionId -or $e.sessionId -eq $sessionId) { $latest = $text }
            }
            continue
        }
        if ($line.IndexOf('"type":"assistant"') -lt 0) { continue }
        $e = Read-Json $line
        if (-not $e -or $e.isSidechain) { continue }
        foreach ($part in @($e.message.content)) {
            if ($part.type -eq 'text' -and ([string]$part.text).Trim()) { $reply = [string]$part.text }
            elseif ($part.type -eq 'tool_use' -and ([string]$part.name).EndsWith('wrap_up')) {
                $data = $part.input
                $ask = [string]$data.ask
                $actions = $data.actions
                if ($actions -is [string]) { $actions = Read-Json $actions }
                $options = @()
                if ($ask) {
                    foreach ($item in @($actions)) {
                        if (-not $item -or $item -is [string]) { continue }
                        if ($item.action) {
                            $label = [string]$item.label
                            if (-not $label) {
                                $label = ([string]$item.action).Replace('_', ' ')
                                $label = $label.Substring(0, 1).ToUpper() + $label.Substring(1)
                            }
                            $options += [pscustomobject]@{ label = $label; reply = $false }
                        } elseif ($item.label) {
                            $options += [pscustomobject]@{ label = [string]$item.label; reply = $true }
                        }
                    }
                }
            }
        }
    }
    $reply = [regex]::Replace($reply, '`|\*\*|__|^#+ |^> ', '', 'Multiline')
    $reply = [regex]::Replace($reply, '\[([^\]]+)\]\([^)]+\)', '$1')
    $reply = [regex]::Replace($reply, '[ \t]+', ' ')
    $reply = [regex]::Replace($reply, '\n{3,}', "`n`n").Trim()
    if ($reply.Length -gt 1500) { $reply = $reply.Substring(0, 1497).TrimEnd() + [char]0x2026 }
    return @{ name = $name; reply = $reply; ask = $ask; options = $options; latest = $latest }
}

function Get-AppSession([string]$sessionId) {
    # The desktop app's record of this session: local_<id>.json holding "cliSessionId".
    $result = @{ localId = $null; record = $null }
    $dir = Get-SessionsDir
    if (-not $sessionId -or -not $dir) { return $result }
    $needle = '"cliSessionId":"' + $sessionId + '"'
    foreach ($f in (Get-ChildItem -Path $dir -Filter 'local_*.json' -Recurse -Depth 2 -ErrorAction SilentlyContinue)) {
        try { $text = [IO.File]::ReadAllText($f.FullName) } catch { continue }
        if ($text.IndexOf($needle) -ge 0) {
            $result.localId = [IO.Path]::GetFileNameWithoutExtension($f.Name)
            $result.record = Read-Json $text
            return $result
        }
    }
    return $result
}

function Get-SessionLink($app) {
    if ($app.localId) { return 'claude://code/continue?session=' + $app.localId }
    return $script:FallbackUrl
}

function Get-SideChatParent($record) {
    # For a "btw" side chat: the name of the session it was forked from; else $null.
    if (-not $record) { return $null }
    $spawned = $record.spawnedFrom
    if (-not $spawned -or -not ($spawned.btw -or $spawned.sideSession)) { return $null }
    $parentId = $record.forkedFromSessionId
    if (-not $parentId) { $parentId = $spawned.sessionId }
    $dir = Get-SessionsDir
    if ($dir -and $parentId) {
        foreach ($f in (Get-ChildItem -Path $dir -Filter ($parentId + '.json') -Recurse -Depth 2 -ErrorAction SilentlyContinue)) {
            $p = Read-Json ([IO.File]::ReadAllText($f.FullName))
            if ($p -and $p.title) { return [string]$p.title }
        }
    }
    if ($spawned.name) { return [string]$spawned.name }
    return 'a session'
}

function Get-CardText($app, [string]$name, [string]$reply, [string]$latest) {
    $parent = Get-SideChatParent $app.record
    if ($null -eq $parent) { return @{ title = $name; body = $reply } }
    $q = [regex]::Replace([regex]::Replace([string]$latest, '^(?i)btw:?\s*', ''), '\s+', ' ').Trim()
    if ($q.Length -gt 160) { $q = $q.Substring(0, 157).TrimEnd() + [char]0x2026 }
    $body = $reply
    if ($q) { $body = "You asked: $q`n`n$reply" }
    return @{ title = ('Side chat ' + [char]0x00B7 + ' ' + $parent); body = $body }
}

function Get-PendingTool([string]$path) {
    # The last tool call with no result yet: what is waiting for your approval or answer.
    $calls = [ordered]@{}
    $answered = @{}
    foreach ($line in (Get-TranscriptLines $path)) {
        if ($line.IndexOf('"tool_use"') -lt 0 -and $line.IndexOf('"tool_result"') -lt 0) { continue }
        $e = Read-Json $line
        if (-not $e -or $e.isSidechain) { continue }
        $content = $e.message.content
        if ($content -is [string]) { continue }
        foreach ($part in @($content)) {
            if ($part.type -eq 'tool_use') { $calls[[string]$part.id] = $part }
            elseif ($part.type -eq 'tool_result') { $answered[[string]$part.tool_use_id] = $true }
        }
    }
    $waiting = @($calls.Keys | Where-Object { -not $answered.ContainsKey($_) })
    if ($waiting.Count -eq 0) { return $null }
    return $calls[$waiting[-1]]
}

function Get-ApprovalCard([string]$path, [string]$message) {
    $tool = $null
    try { $tool = Get-PendingTool $path } catch { }
    if ($tool -and $tool.name -eq 'AskUserQuestion') {
        $questions = @($tool.input.questions | Where-Object { $_ })
        if ($questions.Count -gt 0) {
            $first = $questions[0]
            $body = [string]$first.question
            if ($questions.Count -gt 1) {
                $more = $questions.Count - 1
                $plural = ''; if ($more -gt 1) { $plural = 's' }
                $body += "`n(+$more more question$plural)"
            }
            $opts = @()
            foreach ($o in @($first.options)) { if ($o.label) { $opts += [pscustomobject]@{ label = [string]$o.label; reply = $false } } }
            if (-not $body) { $body = 'Claude has a question for you' }
            return @{ body = $body; ask = 'Choose in the session:'; options = $opts }
        }
    }
    if ($tool) {
        $n = [string]$tool.name; $d = $tool.input
        if ($n -eq 'Bash' -or $n -eq 'PowerShell') {
            $what = [string]$d.description; if (-not $what) { $what = [string]$d.command }
            $body = 'Wants to run: ' + $what
        } elseif (@('Edit', 'Write', 'MultiEdit', 'NotebookEdit') -contains $n) {
            $file = [string]$d.file_path; if (-not $file) { $file = [string]$d.notebook_path }
            if ($file) { $file = ($file -split '[\\/]')[-1] } else { $file = 'a file' }
            $body = 'Wants to change ' + $file
        } elseif ($n -eq 'WebFetch') {
            $u = [string]$d.url; if (-not $u) { $u = 'a web page' }
            $body = 'Wants to open ' + $u
        } else {
            $parts = $n -split '__'
            $body = 'Wants to use ' + $parts[-1].Replace('_', ' ')
        }
        if ($body.Length -gt 220) { $body = $body.Substring(0, 217).TrimEnd() + [char]0x2026 }
        return @{ body = $body; ask = ''; options = @() }
    }
    if (-not $message) { $message = 'Needs your approval' }
    return @{ body = $message; ask = ''; options = @() }
}

# ---- the card queue: hooks drop requests here, the pop-up picks them up -----------
function Get-QueueDir {
    $q = Join-Path (Get-DataDir) 'queue'
    if (-not (Test-Path $q)) { New-Item -ItemType Directory -Path $q -Force | Out-Null }
    return $q
}

function Test-HostRunning {
    $name = 'Local\SessionPopupHost'
    if ($env:SESSION_POPUP_DATA_DIR) { $name += '-' + ($env:SESSION_POPUP_DATA_DIR -replace '[^A-Za-z0-9]', '') }
    $m = $null
    try {
        if ([Threading.Mutex]::TryOpenExisting($name, [ref]$m)) { $m.Dispose(); return $true }
    } catch { return $true }  # exists but not accessible
    return $false
}

function Start-PopupHost {
    $popup = Join-Path $script:PluginRoot 'scripts/popup.ps1'
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"' + $popup + '"'))
}

function Send-QueueItem([hashtable]$item, [switch]$NoStart) {
    $name = '{0:D19}-{1}.json' -f [DateTime]::UtcNow.Ticks, ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $tmp = Join-Path (Get-QueueDir) ($name + '.tmp')
    [IO.File]::WriteAllText($tmp, ($item | ConvertTo-Json -Depth 6), [Text.Encoding]::UTF8)
    Move-Item -LiteralPath $tmp -Destination (Join-Path (Get-QueueDir) $name) -Force
    if ($env:SESSION_POPUP_NO_HOST) { return }  # tests: never start the window
    if (-not $NoStart -and -not (Test-HostRunning)) { Start-PopupHost }
}

# ---- always run the newest installed version ---------------------------------------
function Get-VersionTuple([string]$name) {
    $v = $null
    if ([Version]::TryParse($name, [ref]$v)) { return $v }
    return $null
}

function Get-NewestInstall {
    # Claude Code keeps each installed version in its own folder and a running session keeps
    # the version it started with; handing work to the newest copy applies updates at once.
    $mine = Get-VersionTuple (Split-Path -Leaf $script:PluginRoot)
    if (-not $mine) { return $null }
    $base = Split-Path -Parent $script:PluginRoot
    $best = $null; $bestV = $mine
    foreach ($d in (Get-ChildItem -Path $base -Directory -ErrorAction SilentlyContinue)) {
        $v = Get-VersionTuple $d.Name
        if ($v -and $v -gt $bestV -and (Test-Path (Join-Path $d.FullName 'scripts/hook.ps1'))) { $best = $d.FullName; $bestV = $v }
    }
    return $best
}
