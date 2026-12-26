[CmdletBinding()]
param(
  [Parameter(Position = 0)]
  [string]$Command = "help",

  [string]$Root = "",
  [string]$ProjectName = "",
  [string]$ConvId = "",
  [string]$Role = "",
  [string]$Summary = "",
  [string]$Status = "",
  [string]$Text = "",
  [string]$Section = "Shared Facts & Notes",
  [string]$Decision = "",
  [string]$Rationale = "",
  [string]$Id = "",
  [string]$Title = "",
  [string]$Notes = "",
  [string]$Assign = "",
  [string]$DependsOn = "",
  [string]$Files = "",
  [string[]]$Paths = @(),
  [string]$Reason = "",
  [switch]$Force,
  [switch]$All,
  [string]$To = "all",
  [string]$Type = "info",
  [string]$Body = "",
  [string]$Artifacts = "",
  [switch]$MarkRead,
  [int]$Limit = 20,
  [int]$KeepPerSection = 15,
  [int]$StaleMinutes = 120,
  [switch]$IncludeArchived,
  [string]$Prompt = "",
  [string]$Model = "flash",
  [string]$TaskId = "",
  [string[]]$Tags = @()
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch {}

$Script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Read-Utf8Text([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return "" }
  return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8Text([string]$Path, [string]$Content) {
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
  }
  $tmp = "$Path.tmp.$PID.$([guid]::NewGuid().ToString('N').Substring(0,8))"
  [System.IO.File]::WriteAllText($tmp, $Content, $Script:Utf8NoBom)
  Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Append-Utf8Line([string]$Path, [string]$Line) {
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
  }
  [System.IO.File]::AppendAllText($Path, $Line + "`n", $Script:Utf8NoBom)
}

function Get-ShortId([string]$Id) {
  if (-not $Id) { return "unknown" }
  if ($Id.Length -le 8) { return $Id }
  return $Id.Substring(0, 8)
}

function Get-LockTtlMinutes([string]$CollabDir, [int]$ExplicitMinutes) {
  if ($PSBoundParameters.ContainsKey("StaleMinutes") -or $ExplicitMinutes -ne 120) { return $ExplicitMinutes }
  $cfgPath = Join-Path $CollabDir "config.json"
  if (Test-Path -LiteralPath $cfgPath) {
    try {
      $cfg = Read-JsonFile $cfgPath
      if ($cfg -and $cfg.lockTtlMinutes) { return [int]$cfg.lockTtlMinutes }
    } catch {}
  }
  return $ExplicitMinutes
}

function Test-TimestampOlderThan($IsoStr, [int]$Minutes) {
  if (-not $IsoStr -or $Minutes -le 0) { return $false }
  try {
    $dt = [datetime]::Parse("$IsoStr", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
    return (((Get-Date).ToUniversalTime() - $dt.ToUniversalTime()).TotalMinutes -ge $Minutes)
  } catch { return $false }
}

function Get-NowIso() {
  return (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
}

function Resolve-WorkspaceRoot([string]$StartPath) {
  $p = if ($StartPath) { $StartPath } else { (Get-Location).Path }
  try { $p = (Resolve-Path -LiteralPath $p).Path } catch {}
  $cur = $p
  while ($cur) {
    $candidate = Join-Path $cur ".agents\collab\config.json"
    if (Test-Path -LiteralPath $candidate) { return $cur }
    $gitDir = Join-Path $cur ".git"
    if (Test-Path -LiteralPath $gitDir) {
      if ($Command -eq "init") { return $cur }
      break
    }
    $parent = Split-Path -Parent $cur
    if (-not $parent -or $parent -eq $cur) { break }
    $cur = $parent
  }
  return $p
}

function Get-CollabDir([string]$WsRoot) {
  return (Join-Path $WsRoot ".agents\collab")
}

function Ensure-CollabExists([string]$CollabDir) {
  $cfgPath = Join-Path $CollabDir "config.json"
  if (-not (Test-Path -LiteralPath $cfgPath)) {
    throw "Project collab is not initialized at '$CollabDir'. Run 'collab.ps1 init' first."
  }
}

function Invoke-WithCollabLock([string]$CollabDir, [scriptblock]$Action) {
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($CollabDir.ToLowerInvariant())
  $hashBytes = $sha.ComputeHash($bytes)
  $hash = ([System.BitConverter]::ToString($hashBytes) -replace "-", "").Substring(0, 16)
  $mutex = [System.Threading.Mutex]::new($false, "Local\AntigravityCollab_$hash")
  $acquired = $false
  try {
    try {
      $acquired = $mutex.WaitOne(5000)
    } catch [System.Threading.AbandonedMutexException] {
      $acquired = $true
    }
    if (-not $acquired) {
      throw "Timed out waiting for collab lock on $CollabDir"
    }
    & $Action
  } finally {
    if ($acquired) {
      try { $mutex.ReleaseMutex() } catch {}
    }
    $mutex.Dispose()
  }
}

function Read-JsonFile([string]$Path) {
  $raw = Read-Utf8Text $Path
  if (-not $raw -or -not $raw.Trim()) { return $null }
  return ($raw | ConvertFrom-Json)
}

function Write-JsonFile([string]$Path, $Obj) {
  $json = ConvertTo-Json -InputObject $Obj -Depth 10
  Write-Utf8Text $Path $json
}

function Normalize-RelPath([string]$WsRoot, [string]$InputPath) {
  $trimmed = $InputPath.Trim()
  if (-not $trimmed) { return "" }
  $normRoot = $WsRoot.TrimEnd('\', '/')
  if ([System.IO.Path]::IsPathRooted($trimmed)) {
    $full = [System.IO.Path]::GetFullPath($trimmed)
    if ($full.StartsWith($normRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
      $trimmed = $full.Substring($normRoot.Length).TrimStart('\', '/')
    }
  }
  return ($trimmed -replace '\\', '/').TrimStart('./')
}

function Get-EffectiveConvId([string]$Explicit) {
  if ($Explicit) { return $Explicit }
  if ($env:ANTIGRAVITY_CONVERSATION_ID) { return $env:ANTIGRAVITY_CONVERSATION_ID }
  return "manual-$PID"
}

function Get-SessionObj([string]$CollabDir, [string]$Cid) {
  $p = Join-Path $CollabDir "sessions\$Cid.json"
  if (Test-Path -LiteralPath $p) {
    try { return (Read-JsonFile $p) } catch {}
  }
  return $null
}

function Save-SessionObj([string]$CollabDir, [string]$Cid, [hashtable]$Updates) {
  $sessDir = Join-Path $CollabDir "sessions"
  if (-not (Test-Path -LiteralPath $sessDir)) {
    New-Item -ItemType Directory -Force -Path $sessDir | Out-Null
  }
  $p = Join-Path $sessDir "$Cid.json"
  $existing = Get-SessionObj $CollabDir $Cid
  $obj = [ordered]@{
    conversationId = $Cid
    shortId        = Get-ShortId $Cid
    role           = if ($existing -and $existing.role) { $existing.role } else { "" }
    status         = if ($existing -and $existing.status) { $existing.status } else { "active" }
    summary        = if ($existing -and $existing.summary) { $existing.summary } else { "" }
    startedAt      = if ($existing -and $existing.startedAt) { $existing.startedAt } else { Get-NowIso }
    lastSeen       = Get-NowIso
  }
  foreach ($k in $Updates.Keys) {
    if ($null -ne $Updates[$k] -and "$($Updates[$k])" -ne "") {
      $obj[$k] = $Updates[$k]
    }
  }
  Write-JsonFile $p $obj
  return $obj
}

function Bump-CollabRev([string]$CollabDir, [string]$WriterConvId, [string]$Kind) {
  $statePath = Join-Path $CollabDir "state.json"
  $rev = 1
  if (Test-Path -LiteralPath $statePath) {
    try {
      $st = Read-JsonFile $statePath
      if ($st -and $st.rev) { $rev = [int]$st.rev + 1 }
    } catch {}
  }
  $newState = [ordered]@{
    rev          = $rev
    lastKind     = $Kind
    lastWriter   = $WriterConvId
    updatedAt    = Get-NowIso
  }
  Write-JsonFile $statePath $newState
}

function Read-Messages([string]$CollabDir) {
  $msgPath = Join-Path $CollabDir "messages.jsonl"
  if (-not (Test-Path -LiteralPath $msgPath)) { return @() }
  $lines = [System.IO.File]::ReadAllLines($msgPath, [System.Text.Encoding]::UTF8)
  $list = New-Object System.Collections.ArrayList
  $idx = 0
  foreach ($line in $lines) {
    $idx++
    if (-not $line -or -not $line.Trim()) { continue }
    try {
      $m = $line | ConvertFrom-Json
      if (-not ($m.PSObject.Properties.Name -contains "seq")) {
        $m | Add-Member -NotePropertyName "seq" -NotePropertyValue $idx -Force
      }
      [void]$list.Add($m)
    } catch {}
  }
  return ,$list.ToArray()
}

function Get-CursorPath([string]$CollabDir, [string]$Cid) {
  $cDir = Join-Path $CollabDir "cursors"
  if (-not (Test-Path -LiteralPath $cDir)) {
    New-Item -ItemType Directory -Force -Path $cDir | Out-Null
  }
  return (Join-Path $cDir "$Cid.json")
}

function Invoke-ConversationService([string]$Method, [hashtable]$Payload) {
  if (-not $env:ANTIGRAVITY_LS_ADDRESS -or -not $env:ANTIGRAVITY_CSRF_TOKEN) {
    throw "ANTIGRAVITY_LS_ADDRESS or ANTIGRAVITY_CSRF_TOKEN is not set in environment."
  }
  $uri = "http://$($env:ANTIGRAVITY_LS_ADDRESS)/product.v1.ConversationService/$Method"
  $headers = @{
    "Content-Type"             = "application/json"
    "Connect-Protocol-Version" = "1"
    "x-antigravity-csrf-token" = $env:ANTIGRAVITY_CSRF_TOKEN
  }
  $jsonBody = ConvertTo-Json -InputObject $Payload -Depth 8
  $bodyBytes = $Script:Utf8NoBom.GetBytes($jsonBody)
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $uri -Headers $headers -Body $bodyBytes -TimeoutSec 10
    $text = [System.Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray())
    if (-not $text) { $text = $resp.Content }
    return ($text | ConvertFrom-Json)
  } catch {
    throw "ConversationService/$Method failed (note: if running inside sandbox, rerun this command with BypassSandbox: true): $($_.Exception.Message)"
  }
}

function Get-ProjectInitialProfile([string]$WsRoot) {
  $bullets = New-Object System.Collections.ArrayList
  [void]$bullets.Add("- Workspace: $WsRoot")

  # Git branch (without spawning git.exe)
  $headPath = Join-Path $WsRoot ".git\HEAD"
  if (Test-Path -LiteralPath $headPath) {
    try {
      $headRaw = (Read-Utf8Text $headPath).Trim()
      if ($headRaw -match '^ref:\s*refs/heads/(.+)$') {
        [void]$bullets.Add("- Git Branch: $($Matches[1].Trim())")
      }
    } catch {}
  }

  # Top-level entries
  $ignore = @(".git", ".agents", "node_modules", ".venv", "venv", "__pycache__", "dist", "build", "target")
  $entries = @()
  try {
    $items = Get-ChildItem -LiteralPath $WsRoot -ErrorAction SilentlyContinue | Where-Object { $ignore -notcontains $_.Name } | Select-Object -First 15
    foreach ($it in $items) {
      if ($it.PSIsContainer) { $entries += ($it.Name + "/") } else { $entries += $it.Name }
    }
  } catch {}
  if ($entries.Count -gt 0) {
    [void]$bullets.Add("- Top-level: " + ($entries -join ", "))
  }

  # README heading
  foreach ($rf in @("README.md", "README.zh-CN.md", "readme.md")) {
    $rp = Join-Path $WsRoot $rf
    if (Test-Path -LiteralPath $rp) {
      try {
        $rLines = [System.IO.File]::ReadAllLines($rp, [System.Text.Encoding]::UTF8) | Select-Object -First 15
        $h = $rLines | Where-Object { $_ -match '^\s*#\s+(.+)$' } | Select-Object -First 1
        if ($h -and $h -match '^\s*#\s+(.+)$') {
          $titleText = $Matches[1].Trim()
          if ($titleText.Length -gt 100) { $titleText = $titleText.Substring(0, 100) + "..." }
          [void]$bullets.Add("- README: $titleText")
        }
      } catch {}
      break
    }
  }

  # package.json
  $pkgPath = Join-Path $WsRoot "package.json"
  if (Test-Path -LiteralPath $pkgPath) {
    try {
      $pkg = Read-JsonFile $pkgPath
      if ($pkg) {
        $desc = if ($pkg.description) { " — $($pkg.description)" } else { "" }
        $sc = @()
        if ($pkg.scripts) { $sc = @($pkg.scripts.PSObject.Properties | Select-Object -First 6 | ForEach-Object { $_.Name }) }
        $scText = if ($sc.Count -gt 0) { " | scripts: $($sc -join ', ')" } else { "" }
        [void]$bullets.Add("- Node Package: $($pkg.name)$desc$scText")
      }
    } catch {}
  }

  # pyproject.toml / Cargo.toml / go.mod / plugin.json
  $pyPath = Join-Path $WsRoot "pyproject.toml"
  if (Test-Path -LiteralPath $pyPath) {
    try {
      $pyRaw = Read-Utf8Text $pyPath
      if ($pyRaw -match '(?m)^name\s*=\s*["'']([^"'']+)["'']') {
        [void]$bullets.Add("- Python Project: $($Matches[1])")
      }
    } catch {}
  }
  $cargoPath = Join-Path $WsRoot "Cargo.toml"
  if (Test-Path -LiteralPath $cargoPath) {
    try {
      $cRaw = Read-Utf8Text $cargoPath
      if ($cRaw -match '(?m)^name\s*=\s*["'']([^"'']+)["'']') {
        [void]$bullets.Add("- Rust Crate: $($Matches[1])")
      }
    } catch {}
  }
  $goPath = Join-Path $WsRoot "go.mod"
  if (Test-Path -LiteralPath $goPath) {
    try {
      $gLine = ([System.IO.File]::ReadAllLines($goPath, [System.Text.Encoding]::UTF8) | Select-Object -First 5 | Where-Object { $_ -match '^module\s+(.+)$' } | Select-Object -First 1)
      if ($gLine -and $gLine -match '^module\s+(.+)$') {
        [void]$bullets.Add("- Go Module: $($Matches[1].Trim())")
      }
    } catch {}
  }
  $plgPath = Join-Path $WsRoot "plugin.json"
  if (Test-Path -LiteralPath $plgPath) {
    try {
      $plg = Read-JsonFile $plgPath
      if ($plg -and $plg.name) {
        [void]$bullets.Add("- Antigravity Plugin: $($plg.name)")
      }
    } catch {}
  }

  return ($bullets.ToArray() -join "`n")
}

$wsRoot = Resolve-WorkspaceRoot $Root
$collabDir = Get-CollabDir $wsRoot
$effectiveConvId = Get-EffectiveConvId $ConvId

switch ($Command.ToLowerInvariant()) {
  "init" {
    if (-not (Test-Path -LiteralPath $collabDir)) {
      New-Item -ItemType Directory -Force -Path $collabDir | Out-Null
    }
    foreach ($sub in @("sessions", "cursors", "artifacts")) {
      $sp = Join-Path $collabDir $sub
      if (-not (Test-Path -LiteralPath $sp)) {
        New-Item -ItemType Directory -Force -Path $sp | Out-Null
      }
    }
    Invoke-WithCollabLock $collabDir {
      $cfgPath = Join-Path $collabDir "config.json"
      if (-not (Test-Path -LiteralPath $cfgPath)) {
        $pName = if ($ProjectName) { $ProjectName } else { Split-Path -Leaf $wsRoot }
        $cfg = [ordered]@{
          version     = 1
          projectName = $pName
          projectId   = if ($env:ANTIGRAVITY_PROJECT_ID) { $env:ANTIGRAVITY_PROJECT_ID } else { "" }
          workspace   = $wsRoot
          createdAt   = Get-NowIso
          autoSync    = $true
        }
        Write-JsonFile $cfgPath $cfg
      }
      $giPath = Join-Path $collabDir ".gitignore"
      if (-not (Test-Path -LiteralPath $giPath)) {
        Write-Utf8Text $giPath "*`n"
      }
      $memPath = Join-Path $collabDir "MEMORY.md"
      if (-not (Test-Path -LiteralPath $memPath)) {
        $pName = if ($ProjectName) { $ProjectName } else { Split-Path -Leaf $wsRoot }
        $profileBlock = Get-ProjectInitialProfile $wsRoot
        $memInit = @"
# Project Shared Memory ($pName)

> 所有同项目对话共享此记忆。新对话启动时会自动读取；请保持简洁、高信噪比。

## Project Overview
$profileBlock

## Architecture & Conventions
- （待补充：技术栈、目录约定、代码/文档规范）

## Shared Facts & Notes
"@
        Write-Utf8Text $memPath ($memInit.TrimEnd() + "`n")
      }
      $decPath = Join-Path $collabDir "DECISIONS.md"
      if (-not (Test-Path -LiteralPath $decPath)) {
        $decInit = @"
# Project Decision Log

> 记录各对话共同遵守的关键设计决策与变更结论。

"@
        Write-Utf8Text $decPath $decInit
      }
      $tasksPath = Join-Path $collabDir "tasks.json"
      if (-not (Test-Path -LiteralPath $tasksPath)) {
        Write-JsonFile $tasksPath ([ordered]@{ version = 1; nextId = 1; tasks = @() })
      }
      $locksPath = Join-Path $collabDir "locks.json"
      if (-not (Test-Path -LiteralPath $locksPath)) {
        Write-JsonFile $locksPath ([ordered]@{ version = 1; locks = @{} })
      }
      $msgPath = Join-Path $collabDir "messages.jsonl"
      if (-not (Test-Path -LiteralPath $msgPath)) {
        Write-Utf8Text $msgPath ""
      }
      $statePath = Join-Path $collabDir "state.json"
      if (-not (Test-Path -LiteralPath $statePath)) {
        Write-JsonFile $statePath ([ordered]@{ rev = 1; lastKind = "init"; lastWriter = $effectiveConvId; updatedAt = Get-NowIso })
      }
      Save-SessionObj $collabDir $effectiveConvId @{
        role    = if ($Role) { $Role } else { "coordinator" }
        status  = "active"
        summary = if ($Summary) { $Summary } else { "Initialized project collab hub" }
      } | Out-Null
    }
    Write-Output "Initialized project collab hub at: $collabDir"
  }

  "register" {
    Ensure-CollabExists $collabDir
    $ctx = @{ sess = $null }
    Invoke-WithCollabLock $collabDir {
      $updates = @{}
      if ($Role) { $updates["role"] = $Role }
      if ($Status) { $updates["status"] = $Status }
      if ($Summary) { $updates["summary"] = $Summary }
      $ctx.sess = Save-SessionObj $collabDir $effectiveConvId $updates
    }
    Write-Output (ConvertTo-Json -InputObject $ctx.sess -Depth 4)
  }

  "remember" {
    Ensure-CollabExists $collabDir
    if (-not $Text) { throw "-Text is required for 'remember'." }
    Invoke-WithCollabLock $collabDir {
      $memPath = Join-Path $collabDir "MEMORY.md"
      $content = Read-Utf8Text $memPath
      $sess = Get-SessionObj $collabDir $effectiveConvId
      $rLabel = if ($Role) { $Role } elseif ($sess -and $sess.role) { $sess.role } else { "agent" }
      $stamp = (Get-Date).ToString("yyyy-MM-dd HH:mm")
      $bullet = "- [$stamp | $rLabel($(Get-ShortId $effectiveConvId))] $Text"
      $header = "## $Section"
      if ($content -match "(?m)^$([regex]::Escape($header))\s*$") {
        $pattern = "(?ms)(^$([regex]::Escape($header))\s*\r?\n)(.*?)(?=^\#\# |\z)"
        $content = [regex]::Replace($content, $pattern, {
          param($m)
          $head = $m.Groups[1].Value
          $body = $m.Groups[2].Value.TrimEnd()
          if ($body) { return "$head$body`n$bullet`n`n" }
          return "$head$bullet`n`n"
        }, 1)
      } else {
        $content = $content.TrimEnd() + "`n`n$header`n$bullet`n"
      }
      Write-Utf8Text $memPath ($content.TrimEnd() + "`n")
      Bump-CollabRev $collabDir $effectiveConvId "memory"
    }
    Write-Output "Saved memory note under '## $Section'."
  }

  "compact-memory" {
    Ensure-CollabExists $collabDir
    $keep = if ($KeepPerSection -gt 0) { $KeepPerSection } else { 15 }
    $stats = @{ archived = 0 }
    $archiveFile = ""
    Invoke-WithCollabLock $collabDir {
      $memPath = Join-Path $collabDir "MEMORY.md"
      $content = Read-Utf8Text $memPath
      if (-not $content.Trim()) { return }
      $lines = $content -split "\r?\n"
      $outLines = New-Object System.Collections.ArrayList
      $archivedSections = New-Object System.Collections.ArrayList

      $curHeader = ""
      $curSectionLines = New-Object System.Collections.ArrayList

      $flushSection = {
        param($hdr, $secLines)
        if (-not $hdr -or $hdr -match '^##\s+(Project Overview|Architecture & Conventions)\s*$') {
          if ($hdr) { [void]$outLines.Add($hdr) }
          foreach ($l in $secLines) { [void]$outLines.Add($l) }
          return
        }
        $bullets = @($secLines | Where-Object { $_ -match '^\s*-\s+\[' })
        $other = @($secLines | Where-Object { $_ -notmatch '^\s*-\s+\[' -and $_.Trim() -ne "" })
        [void]$outLines.Add($hdr)
        foreach ($o in $other) { [void]$outLines.Add($o) }
        if ($bullets.Count -gt $keep) {
          $dropCount = $bullets.Count - $keep
          $toArchive = $bullets[0..($dropCount - 1)]
          $toKeep = $bullets[$dropCount..($bullets.Count - 1)]
          $stats.archived += $toArchive.Count
          [void]$archivedSections.Add($hdr)
          foreach ($a in $toArchive) { [void]$archivedSections.Add($a) }
          [void]$archivedSections.Add("")
          foreach ($k in $toKeep) { [void]$outLines.Add($k) }
        } else {
          foreach ($b in $bullets) { [void]$outLines.Add($b) }
        }
        [void]$outLines.Add("")
      }

      foreach ($ln in $lines) {
        if ($ln -match '^##\s+') {
          & $flushSection $curHeader $curSectionLines
          $curHeader = $ln
          $curSectionLines = New-Object System.Collections.ArrayList
        } else {
          [void]$curSectionLines.Add($ln)
        }
      }
      & $flushSection $curHeader $curSectionLines

      if ($stats.archived -gt 0) {
        $archDir = Join-Path $collabDir "archive"
        if (-not (Test-Path -LiteralPath $archDir)) {
          New-Item -ItemType Directory -Force -Path $archDir | Out-Null
        }
        $archiveFile = Join-Path $archDir ("MEMORY-" + (Get-Date).ToString("yyyyMM") + ".md")
        $archBody = "`n<!-- Archived at $((Get-Date).ToString('yyyy-MM-dd HH:mm')) -->`n" + ($archivedSections -join "`n")
        Append-Utf8Line $archiveFile $archBody.TrimEnd()
        $newMem = (($outLines -join "`n").TrimEnd()) + "`n"
        Write-Utf8Text $memPath $newMem
        Bump-CollabRev $collabDir $effectiveConvId "memory"
      }
    }
    if ($stats.archived -gt 0) {
      Write-Output "Archived $($stats.archived) older memory entries to $archiveFile (kept latest $keep per section)."
    } else {
      Write-Output "Nothing to compact (all sections within $keep entries)."
    }
  }

  "decide" {
    Ensure-CollabExists $collabDir
    if (-not $Decision) { throw "-Decision is required for 'decide'." }
    Invoke-WithCollabLock $collabDir {
      $decPath = Join-Path $collabDir "DECISIONS.md"
      $sess = Get-SessionObj $collabDir $effectiveConvId
      $rLabel = if ($Role) { $Role } elseif ($sess -and $sess.role) { $sess.role } else { "agent" }
      $stamp = (Get-Date).ToString("yyyy-MM-dd HH:mm")
      $entry = "## [$stamp] $Decision`n- **By**: $rLabel ($(Get-ShortId $effectiveConvId))`n"
      if ($Rationale) {
        $entry += "- **Rationale**: $Rationale`n"
      }
      $entry += "`n"
      Append-Utf8Line $decPath $entry.TrimEnd()
      Bump-CollabRev $collabDir $effectiveConvId "decision"
    }
    Write-Output "Recorded decision: $Decision"
  }

  "task-add" {
    Ensure-CollabExists $collabDir
    if (-not $Title) { throw "-Title is required for 'task-add'." }
    $ctx = @{ created = $null }
    Invoke-WithCollabLock $collabDir {
      $tasksPath = Join-Path $collabDir "tasks.json"
      $db = Read-JsonFile $tasksPath
      $nextId = [int]$db.nextId
      $tid = "T-$nextId"
      $deps = @()
      if ($DependsOn) { $deps = @($DependsOn -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
      $fileList = @()
      if ($Files) { $fileList = @($Files -split ',' | ForEach-Object { Normalize-RelPath $wsRoot $_ } | Where-Object { $_ }) }
      $newTask = [ordered]@{
        id          = $tid
        title       = $Title
        status      = if ($Status) { $Status } else { "todo" }
        owner       = $Assign
        notes       = $Notes
        dependsOn   = $deps
        files       = $fileList
        createdBy   = $effectiveConvId
        createdAt   = Get-NowIso
        updatedAt   = Get-NowIso
      }
      $list = New-Object System.Collections.ArrayList
      foreach ($t in @($db.tasks)) { if ($t) { [void]$list.Add($t) } }
      [void]$list.Add($newTask)
      $outDb = [ordered]@{
        version = 1
        nextId  = $nextId + 1
        tasks   = [object[]]$list.ToArray()
      }
      Write-JsonFile $tasksPath $outDb
      Bump-CollabRev $collabDir $effectiveConvId "task"
      $ctx.created = $newTask
    }
    Write-Output (ConvertTo-Json -InputObject $ctx.created -Depth 6)
  }

  "task-update" {
    Ensure-CollabExists $collabDir
    if (-not $Id) { throw "-Id is required for 'task-update'." }
    $ctx = @{ updated = $null }
    Invoke-WithCollabLock $collabDir {
      $tasksPath = Join-Path $collabDir "tasks.json"
      $db = Read-JsonFile $tasksPath
      $list = New-Object System.Collections.ArrayList
      $found = $false
      foreach ($t in @($db.tasks)) {
        if (-not $t) { continue }
        if ($t.id -eq $Id) {
          $found = $true
          $ht = [ordered]@{
            id        = $t.id
            title     = if ($Title) { $Title } else { $t.title }
            status    = if ($Status) { $Status } else { $t.status }
            owner     = if ($Assign) { $Assign } elseif ($Role) { $Role } elseif ($t.owner) { $t.owner } else { "" }
            notes     = if ($Notes) { $Notes } else { $t.notes }
            dependsOn = @($t.dependsOn)
            files     = @($t.files)
            createdBy = $t.createdBy
            createdAt = $t.createdAt
            updatedAt = Get-NowIso
          }
          [void]$list.Add($ht)
          $ctx.updated = $ht
        } else {
          [void]$list.Add($t)
        }
      }
      if (-not $found) { throw "Task '$Id' not found." }
      $outDb = [ordered]@{
        version = 1
        nextId  = [int]$db.nextId
        tasks   = [object[]]$list.ToArray()
      }
      Write-JsonFile $tasksPath $outDb
      Bump-CollabRev $collabDir $effectiveConvId "task"
    }
    Write-Output (ConvertTo-Json -InputObject $ctx.updated -Depth 6)
  }

  "task-list" {
    Ensure-CollabExists $collabDir
    $db = Read-JsonFile (Join-Path $collabDir "tasks.json")
    $tasks = @($db.tasks | Where-Object { $_ })
    if ($Status) { $tasks = @($tasks | Where-Object { $_.status -eq $Status }) }
    Write-Output (ConvertTo-Json -InputObject $tasks -Depth 6)
  }

  "claim" {
    Ensure-CollabExists $collabDir
    if (-not $Paths -or $Paths.Count -eq 0) { throw "-Paths is required for 'claim'." }
    $normPaths = @()
    foreach ($p in $Paths) {
      foreach ($sub in ($p -split ',')) {
        $np = Normalize-RelPath $wsRoot $sub
        if ($np) { $normPaths += $np }
      }
    }
    if ($normPaths.Count -eq 0) { throw "No valid paths supplied." }
    $ctx = @{
      conflicts = (New-Object System.Collections.ArrayList)
      reclaimed = (New-Object System.Collections.ArrayList)
    }
    $ttl = Get-LockTtlMinutes $collabDir $StaleMinutes
    Invoke-WithCollabLock $collabDir {
      $locksPath = Join-Path $collabDir "locks.json"
      $db = Read-JsonFile $locksPath
      $map = [ordered]@{}
      if ($db -and $db.locks) {
        foreach ($prop in $db.locks.PSObject.Properties) {
          $map[$prop.Name] = $prop.Value
        }
      }
      $sess = Get-SessionObj $collabDir $effectiveConvId
      $rLabel = if ($Role) { $Role } elseif ($sess -and $sess.role) { $sess.role } else { "agent" }
      foreach ($np in $normPaths) {
        if ($map.Contains($np)) {
          $holder = $map[$np]
          if ($holder.convId -ne $effectiveConvId -and -not $Force) {
            # Check if holder session is marked done or exceeds stale TTL
            $hSess = Get-SessionObj $collabDir $holder.convId
            $isDone = ($hSess -and $hSess.status -eq "done")
            $refTs = if ($hSess -and $hSess.lastSeen) { $hSess.lastSeen } else { $holder.claimedAt }
            $isStale = Test-TimestampOlderThan $refTs $ttl
            if (-not $isDone -and -not $isStale) {
              [void]$ctx.conflicts.Add([ordered]@{ path = $np; heldBy = $holder.convId; role = $holder.role; reason = $holder.reason; claimedAt = $holder.claimedAt })
              continue
            }
            if ($isStale -and -not $isDone) {
              [void]$ctx.reclaimed.Add("$np (from stale $(Get-ShortId $holder.convId))")
            }
          }
        }
        $map[$np] = [ordered]@{
          convId    = $effectiveConvId
          shortId   = Get-ShortId $effectiveConvId
          role      = $rLabel
          reason    = $Reason
          claimedAt = Get-NowIso
        }
      }
      if ($ctx.conflicts.Count -gt 0) {
        $msg = ConvertTo-Json -InputObject @($ctx.conflicts.ToArray()) -Depth 4
        [Console]::Error.WriteLine("Lock conflict detected (coordinate via 'send' or pass -Force if stale):`n$msg")
        exit 2
      }
      Write-JsonFile $locksPath ([ordered]@{ version = 1; locks = $map })
      Bump-CollabRev $collabDir $effectiveConvId "lock"
    }
    if ($ctx.reclaimed.Count -gt 0) {
      Write-Output ("Reclaimed stale lock(s): " + ($ctx.reclaimed.ToArray() -join ", "))
    }
    Write-Output ("Claimed: " + ($normPaths -join ", "))
  }

  "release" {
    Ensure-CollabExists $collabDir
    $ctx = @{ released = (New-Object System.Collections.ArrayList) }
    Invoke-WithCollabLock $collabDir {
      $locksPath = Join-Path $collabDir "locks.json"
      $db = Read-JsonFile $locksPath
      $map = [ordered]@{}
      if ($db -and $db.locks) {
        $targets = @()
        foreach ($p in $Paths) {
          foreach ($sub in ($p -split ',')) {
            $np = Normalize-RelPath $wsRoot $sub
            if ($np) { $targets += $np }
          }
        }
        foreach ($prop in $db.locks.PSObject.Properties) {
          $val = $prop.Value
          $shouldDrop = $false
          if ($All -and ($val.convId -eq $effectiveConvId -or $Force)) {
            $shouldDrop = $true
          } elseif ($targets -contains $prop.Name -and ($val.convId -eq $effectiveConvId -or $Force)) {
            $shouldDrop = $true
          }
          if ($shouldDrop) {
            [void]$ctx.released.Add($prop.Name)
          } else {
            $map[$prop.Name] = $val
          }
        }
      }
      Write-JsonFile $locksPath ([ordered]@{ version = 1; locks = $map })
      if ($ctx.released.Count -gt 0) { Bump-CollabRev $collabDir $effectiveConvId "lock" }
    }
    Write-Output ("Released: " + $(if ($ctx.released.Count -gt 0) { $ctx.released.ToArray() -join ", " } else { "(none)" }))
  }

  "prune" {
    Ensure-CollabExists $collabDir
    $ttl = Get-LockTtlMinutes $collabDir $StaleMinutes
    $ctx = @{
      droppedLocks    = (New-Object System.Collections.ArrayList)
      droppedSessions = 0
    }
    Invoke-WithCollabLock $collabDir {
      $locksPath = Join-Path $collabDir "locks.json"
      $db = Read-JsonFile $locksPath
      $map = [ordered]@{}
      if ($db -and $db.locks) {
        foreach ($prop in $db.locks.PSObject.Properties) {
          $val = $prop.Value
          $hSess = Get-SessionObj $collabDir $val.convId
          $isDone = ($hSess -and $hSess.status -eq "done")
          $refTs = if ($hSess -and $hSess.lastSeen) { $hSess.lastSeen } else { $val.claimedAt }
          if ($isDone -or (Test-TimestampOlderThan $refTs $ttl)) {
            [void]$ctx.droppedLocks.Add($prop.Name)
          } else {
            $map[$prop.Name] = $val
          }
        }
      }
      if ($ctx.droppedLocks.Count -gt 0) {
        Write-JsonFile $locksPath ([ordered]@{ version = 1; locks = $map })
        Bump-CollabRev $collabDir $effectiveConvId "lock"
      }
      $sessDir = Join-Path $collabDir "sessions"
      foreach ($sf in (Get-ChildItem -LiteralPath $sessDir -Filter "*.json" -ErrorAction SilentlyContinue)) {
        try {
          $so = Read-JsonFile $sf.FullName
          if ($so -and $so.conversationId -ne $effectiveConvId -and (Test-TimestampOlderThan $so.lastSeen 10080)) {
            Remove-Item -LiteralPath $sf.FullName -Force
            $ctx.droppedSessions++
          }
        } catch {}
      }
    }
    Write-Output "Pruned $($ctx.droppedLocks.Count) stale lock(s) and $($ctx.droppedSessions) expired session(s) (>7d)."
  }

  "send" {
    Ensure-CollabExists $collabDir
    if (-not $Body) { throw "-Body is required for 'send'." }
    $ctx = @{ sentObj = $null }
    Invoke-WithCollabLock $collabDir {
      $msgPath = Join-Path $collabDir "messages.jsonl"
      $existingLines = if (Test-Path -LiteralPath $msgPath) {
        [System.IO.File]::ReadAllLines($msgPath, [System.Text.Encoding]::UTF8) | Where-Object { $_ -and $_.Trim() }
      } else { @() }
      $seq = @($existingLines).Count + 1
      $sess = Get-SessionObj $collabDir $effectiveConvId
      $rLabel = if ($Role) { $Role } elseif ($sess -and $sess.role) { $sess.role } else { "agent" }
      $artList = @()
      if ($Artifacts) { $artList = @($Artifacts -split ',' | ForEach-Object { Normalize-RelPath $wsRoot $_ } | Where-Object { $_ }) }
      $msg = [ordered]@{
        seq        = $seq
        id         = "M-$seq"
        ts         = Get-NowIso
        fromConvId = $effectiveConvId
        fromShort  = Get-ShortId $effectiveConvId
        fromRole   = $rLabel
        to         = if ($To) { $To } else { "all" }
        type       = if ($Type) { $Type } else { "info" }
        body       = $Body
        artifacts  = $artList
      }
      $line = ConvertTo-Json -InputObject $msg -Compress -Depth 6
      Append-Utf8Line $msgPath $line
      Bump-CollabRev $collabDir $effectiveConvId "message"
      $ctx.sentObj = $msg
    }
    Write-Output (ConvertTo-Json -InputObject $ctx.sentObj -Depth 4)
  }

  "inbox" {
    Ensure-CollabExists $collabDir
    $allMsgs = Read-Messages $collabDir
    $sess = Get-SessionObj $collabDir $effectiveConvId
    $myRole = if ($Role) { $Role } elseif ($sess -and $sess.role) { $sess.role } else { "" }
    $cursorPath = Get-CursorPath $collabDir $effectiveConvId
    $lastSeq = 0
    if (-not $All -and (Test-Path -LiteralPath $cursorPath)) {
      try {
        $cur = Read-JsonFile $cursorPath
        if ($cur -and $cur.lastMsgSeq) { $lastSeq = [int]$cur.lastMsgSeq }
      } catch {}
    }
    $matched = @()
    $maxSeq = $lastSeq
    foreach ($m in $allMsgs) {
      if ([int]$m.seq -gt $maxSeq) { $maxSeq = [int]$m.seq }
      if (-not $All -and [int]$m.seq -le $lastSeq) { continue }
      if (-not $All -and $m.fromConvId -eq $effectiveConvId) { continue }
      $isForMe = ($m.to -eq "all") -or ($m.to -eq $effectiveConvId) -or ($m.to -eq (Get-ShortId $effectiveConvId)) -or ($myRole -and $m.to -eq $myRole)
      if ($All -or $isForMe) { $matched += $m }
    }
    if ($Limit -gt 0 -and $matched.Count -gt $Limit) {
      $matched = $matched[($matched.Count - $Limit)..($matched.Count - 1)]
    }
    if ($MarkRead) {
      $st = Read-JsonFile (Join-Path $collabDir "state.json")
      $curObj = [ordered]@{
        conversationId = $effectiveConvId
        lastMsgSeq     = $maxSeq
        lastStateRev   = if ($st -and $st.rev) { [int]$st.rev } else { 0 }
        updatedAt      = Get-NowIso
      }
      Write-JsonFile $cursorPath $curObj
    }
    Write-Output (ConvertTo-Json -InputObject @($matched) -Depth 6)
  }

  "status" {
    Ensure-CollabExists $collabDir
    $cfg = Read-JsonFile (Join-Path $collabDir "config.json")
    $sessFiles = Get-ChildItem -LiteralPath (Join-Path $collabDir "sessions") -Filter "*.json" -ErrorAction SilentlyContinue
    $sessions = @()
    foreach ($sf in $sessFiles) {
      try { $sessions += (Read-JsonFile $sf.FullName) } catch {}
    }
    $tasksDb = Read-JsonFile (Join-Path $collabDir "tasks.json")
    $locksDb = Read-JsonFile (Join-Path $collabDir "locks.json")
    $allMsgs = Read-Messages $collabDir
    $cursorPath = Get-CursorPath $collabDir $effectiveConvId
    $lastSeq = 0
    if (Test-Path -LiteralPath $cursorPath) {
      try { $lastSeq = [int](Read-JsonFile $cursorPath).lastMsgSeq } catch {}
    }
    $unread = @($allMsgs | Where-Object { [int]$_.seq -gt $lastSeq -and $_.fromConvId -ne $effectiveConvId })
    $recentMsgs = if ($allMsgs.Count -gt 8) { $allMsgs[($allMsgs.Count - 8)..($allMsgs.Count - 1)] } else { $allMsgs }
    $out = [ordered]@{
      project      = $cfg
      selfConvId   = $effectiveConvId
      sessions     = @($sessions)
      tasks        = @($tasksDb.tasks | Where-Object { $_ })
      locks        = $locksDb.locks
      unreadCount  = $unread.Count
      recentMsgs   = @($recentMsgs)
    }
    Write-Output (ConvertTo-Json -InputObject $out -Depth 8)
  }

  "peers" {
    if (-not $env:ANTIGRAVITY_PROJECT_ID) {
      throw "ANTIGRAVITY_PROJECT_ID is not set; cannot query same-project conversations."
    }
    $payload = @{
      projectId       = $env:ANTIGRAVITY_PROJECT_ID
      pageSize        = 50
      includeArchived = [bool]$IncludeArchived
    }
    $resp = Invoke-ConversationService "ListConversations" $payload
    $convs = @($resp.conversations | Where-Object { $_ })
    $sessMap = @{}
    if (Test-Path -LiteralPath (Join-Path $collabDir "sessions")) {
      foreach ($sf in (Get-ChildItem -LiteralPath (Join-Path $collabDir "sessions") -Filter "*.json" -ErrorAction SilentlyContinue)) {
        try {
          $so = Read-JsonFile $sf.FullName
          if ($so -and $so.conversationId) { $sessMap[$so.conversationId] = $so }
        } catch {}
      }
    }
    $result = @()
    foreach ($c in $convs) {
      $titleText = if ($c.annotations -and $c.annotations.title) { $c.annotations.title } elseif ($c.state -and $c.state.summary) { $c.state.summary } else { "(untitled)" }
      $localSess = if ($sessMap.ContainsKey($c.id)) { $sessMap[$c.id] } else { $null }
      $result += [ordered]@{
        id         = $c.id
        shortId    = Get-ShortId $c.id
        isSelf     = ($c.id -eq $effectiveConvId)
        title      = $titleText
        runState   = if ($c.state) { $c.state.runState } else { "" }
        updateTime = if ($c.state) { $c.state.updateTime } else { "" }
        tags       = if ($c.metadata -and $c.metadata.tags) { @($c.metadata.tags) } else { @() }
        collabRole = if ($localSess) { $localSess.role } else { "" }
        collabStatus = if ($localSess) { $localSess.status } else { "" }
      }
    }
    Write-Output (ConvertTo-Json -InputObject @($result) -Depth 6)
  }

  "spawn" {
    if (-not $env:ANTIGRAVITY_PROJECT_ID) {
      throw "ANTIGRAVITY_PROJECT_ID is not set; cannot spawn a same-project conversation."
    }
    if (-not $Title -or -not $Prompt) {
      throw "-Title and -Prompt are required for 'spawn'."
    }
    $tagList = @("project-collab")
    if ($Tags) {
      foreach ($t in $Tags) {
        foreach ($sub in ($t -split ',')) {
          $st = $sub.Trim()
          if ($st -and ($tagList -notcontains $st)) { $tagList += $st }
        }
      }
    }
    $taskLine = if ($TaskId) { "- Assigned Task ID: $TaskId`n" } else { "" }
    $roleLine = if ($Role) { "- Assigned Role: $Role`n" } else { "" }
    $fullPrompt = @"
[Project Collab Teammate Dispatch]
You were spawned as a collaborating teammate conversation in the same project by conversation $(Get-ShortId $effectiveConvId).
$roleLine$taskLine
First, read `.agents/collab/MEMORY.md` and run the `project-collab` skill's `register` + `status` commands (with your role) so other conversations know you are active. Before editing shared files, check/acquire locks via `claim`. Report progress and results back via `send` and update your task when done.

Assignment:
$Prompt
"@
    $payload = @{
      projectId = $env:ANTIGRAVITY_PROJECT_ID
      title     = $Title
      model     = if ($Model) { $Model } else { "flash" }
      tags      = @($tagList)
      prompt    = @(@{ text = $fullPrompt })
    }
    $resp = Invoke-ConversationService "CreateConversation" $payload
    $newConv = $resp.conversation
    if ($newConv -and $newConv.id -and (Test-Path -LiteralPath (Join-Path $collabDir "config.json"))) {
      Invoke-WithCollabLock $collabDir {
        Save-SessionObj $collabDir $newConv.id @{
          role    = if ($Role) { $Role } else { $Title }
          status  = "active"
          summary = "Spawned by $(Get-ShortId $effectiveConvId) for: $Title"
        } | Out-Null
      }
    }
    Write-Output (ConvertTo-Json -InputObject $newConv -Depth 6)
  }

  default {
    Write-Output @"
Project Collab CLI (collab.ps1)
Commands:
  init        [-ProjectName <name>] [-Role <role>]
  register    [-Role <role>] [-Status <active|idle|blocked|done>] [-Summary <text>]
  status
  remember       -Text <text> [-Section <name>]
  compact-memory [-KeepPerSection <n>]
  decide         -Decision <text> [-Rationale <text>]
  task-add    -Title <text> [-Notes <text>] [-Assign <id|role>] [-DependsOn <T-1,T-2>] [-Files <a,b>]
  task-update -Id <T-1> [-Status <todo|in_progress|blocked|done|cancelled>] [-Assign <id|role>] [-Notes <text>]
  task-list   [-Status <status>]
  claim          -Paths <a,b> [-Reason <text>] [-StaleMinutes <n>] [-Force]
  release        [-Paths <a,b> | -All]
  prune          [-StaleMinutes <n>]
  send        -Body <text> [-To <all|convId|role>] [-Type <info|handoff|question|reply|alert>] [-Artifacts <a,b>]
  inbox       [-MarkRead] [-All] [-Limit <n>]
  peers       [-IncludeArchived]            (requires BypassSandbox: true)
  spawn       -Title <t> -Prompt <p> [-Role <r>] [-TaskId <T-1>] [-Model <flash|pro>]  (requires BypassSandbox: true)
"@
  }
}
