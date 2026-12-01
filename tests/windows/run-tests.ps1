# Offline tests for the Windows plugin. Run with Windows PowerShell 5.1 or PowerShell 7:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/windows/run-tests.ps1
# Uses made-up sessions in a temporary folder; never starts the pop-up window.
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'windows/scripts'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('session-popup-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp | Out-Null
$env:SESSION_POPUP_DATA_DIR = Join-Path $tmp 'data'
$env:SESSION_POPUP_SESSIONS_DIR = Join-Path $tmp 'sessions'
$env:SESSION_POPUP_INLINE = '1'
$env:SESSION_POPUP_NO_HOST = '1'
$failed = 0
function Check([string]$name, [bool]$ok) {
    if ($ok) { "  ok    $name" } else { "  FAIL  $name"; $script:failed++ }
}
function Write-Lines([string]$path, $objects) {
    [IO.File]::WriteAllLines($path, [string[]]@($objects | ForEach-Object { $_ | ConvertTo-Json -Depth 8 -Compress }))
}

# syntax
foreach ($f in Get-ChildItem -Path $scripts -Filter *.ps1) {
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
    Check "$($f.Name) parses" ($errs.Count -eq 0)
}

# made-up app records: a parent, a side chat of it, a scheduled task
$org = Join-Path $env:SESSION_POPUP_SESSIONS_DIR 'acct/org'
New-Item -ItemType Directory -Path $org -Force | Out-Null
'{"sessionId":"local_parent","cliSessionId":"cli-parent","title":"Weekly report"}' | Set-Content (Join-Path $org 'local_parent.json')
'{"sessionId":"local_side","cliSessionId":"cli-side","forkedFromSessionId":"local_parent","spawnedFrom":{"btw":true,"sessionId":"local_parent"}}' | Set-Content (Join-Path $org 'local_side.json')
'{"sessionId":"local_job","cliSessionId":"cli-job","scheduledTaskId":"t1"}' | Set-Content (Join-Path $org 'local_job.json')

$t1 = Join-Path $tmp 'parent.jsonl'
Write-Lines $t1 @(
    @{ type = 'user'; sessionId = 'cli-parent'; message = @{ role = 'user'; content = 'Make the weekly report' } },
    @{ type = 'custom-title'; customTitle = 'Weekly report' },
    @{ type = 'assistant'; message = @{ content = @(@{ type = 'tool_use'; id = 'w1'; name = 'mcp__ccd_turn__wrap_up';
                    input = @{ recap = 'r'; ask = 'Send it to Sean?'; actions = @(@{ label = 'Yes, send it' }, @{ action = 'commit' }) } }) } },
    @{ type = 'assistant'; message = @{ content = @(@{ type = 'text'; text = 'The **report** is ready. See [it](x.md).' }) } }
)
$t2 = Join-Path $tmp 'side.jsonl'
Write-Lines $t2 @(
    @{ type = 'assistant'; sessionId = 'cli-parent'; message = @{ content = @(@{ type = 'text'; text = 'Parent reply' }) } },
    @{ type = 'user'; sessionId = 'cli-side'; message = @{ role = 'user'; content = @(@{ type = 'text'; text = "<system-reminder>`nforked`n</system-reminder>" }, @{ type = 'text'; text = "<!-- attach -->`n> quote`n`nbtw: what about last week?" }) } },
    @{ type = 'assistant'; sessionId = 'cli-side'; message = @{ content = @(@{ type = 'text'; text = 'Last week was flat.' }) } }
)
$t3 = Join-Path $tmp 'busy.jsonl'
Write-Lines $t3 @(
    @{ type = 'user'; timestamp = ([DateTime]::UtcNow.ToString('o')); toolUseResult = @{ backgroundTaskId = 'b1' } },
    @{ type = 'user'; toolUseResult = @(@{ type = 'text'; text = 'a list, not a launch' }) }
)

. (Join-Path $scripts 'lib.ps1')
$r = Read-Session $t1 'cli-parent'
Check 'title, reply and buttons' ($r.name -eq 'Weekly report' -and $r.reply -eq 'The report is ready. See it.' -and $r.ask -eq 'Send it to Sean?' -and
    (@($r.options | ForEach-Object { $_.label }) -join ',') -eq 'Yes, send it,Commit')
$s = Read-Session $t2 'cli-side'
$text = Get-CardText (Get-AppSession 'cli-side') $s.name $s.reply $s.latest
Check 'side chat label' ($text.title -eq ('Side chat ' + [char]0x00B7 + ' Weekly report') -and $text.body.StartsWith('You asked: what about last week?'))
Check 'background work counted, lists ignored' ((Get-PendingBackground $t3) -eq 1)
Check 'session link' ((Get-SessionLink (Get-AppSession 'cli-parent')) -eq 'claude://code/continue?session=local_parent')

$hook = Join-Path $scripts 'hook.ps1'
function Invoke-Hook([string]$json) { $json | & powershell -NoProfile -ExecutionPolicy Bypass -File $hook }
if (-not (Get-Command powershell -ErrorAction SilentlyContinue)) {
    function Invoke-Hook([string]$json) { $json | & pwsh -NoProfile -File $hook }
}
Invoke-Hook ('{"hook_event_name":"Stop","session_id":"cli-parent","transcript_path":' + ($t1 | ConvertTo-Json) + '}')
Invoke-Hook ('{"hook_event_name":"Stop","session_id":"cli-job","transcript_path":' + ($t1 | ConvertTo-Json) + '}')
Invoke-Hook ('{"hook_event_name":"Stop","session_id":"cli-parent","transcript_path":' + ($t3 | ConvertTo-Json) + '}')
Invoke-Hook '{"hook_event_name":"UserPromptSubmit","session_id":"cli-parent"}'
$queue = @(Get-ChildItem (Join-Path $env:SESSION_POPUP_DATA_DIR 'queue') -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json })
Check 'hook queued one card and one clear (scheduled task and busy session skipped)' ($queue.Count -eq 2 -and $queue[0].op -eq 'add' -and $queue[1].op -eq 'remove')
Check 'card carries title and link' ($queue[0].title -eq 'Weekly report' -and $queue[0].url -eq 'claude://code/continue?session=local_parent')

Remove-Item -Recurse -Force $tmp
if ($failed) { "$failed failed"; exit 1 } else { 'all passed' }
