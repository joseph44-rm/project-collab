function Format-MemoryExcerpt([string]$MemText, [int]$MaxChars = 2200) {
  $trimmed = $MemText.Trim()
  if (-not $trimmed) { return "" }
  if ($trimmed.Length -le $MaxChars) { return $trimmed }

  $lines = $trimmed -split "\r?\n"
  $sections = New-Object System.Collections.ArrayList
  $curTitle = ""
  $curLines = New-Object System.Collections.ArrayList
  foreach ($ln in $lines) {
    if ($ln -match '^##\s+(.+)$') {
      [void]$sections.Add([pscustomobject]@{ title = $curTitle; lines = @($curLines.ToArray()) })
      $curTitle = $ln
      $curLines = New-Object System.Collections.ArrayList
    } else {
      [void]$curLines.Add($ln)
    }
  }
  [void]$sections.Add([pscustomobject]@{ title = $curTitle; lines = @($curLines.ToArray()) })

  $headParts = New-Object System.Collections.ArrayList
  $tailParts = New-Object System.Collections.ArrayList
  foreach ($sec in $sections) {
    $secText = if ($sec.title) { ($sec.title + "`n" + ($sec.lines -join "`n")).Trim() } else { ($sec.lines -join "`n").Trim() }
    if (-not $secText) { continue }
    if (-not $sec.title -or $sec.title -match 'Project Overview|Architecture & Conventions') {
      [void]$headParts.Add($secText)
    } else {
      [void]$tailParts.Add($sec)
    }
  }

  $out = New-Object System.Text.StringBuilder
  $headJoined = ($headParts -join "`n`n").Trim()
  if ($headJoined.Length -gt 950) { $headJoined = $headJoined.Substring(0, 950) + "`n..." }
  if ($headJoined) { [void]$out.AppendLine($headJoined) }

  $remaining = $MaxChars - $out.Length - 80
  if ($remaining -lt 400) { $remaining = 400 }
  $perSecBudget = if ($tailParts.Count -gt 0) { [Math]::Max(300, [int]($remaining / $tailParts.Count)) } else { $remaining }

  foreach ($sec in $tailParts) {
    $nonEmpty = @($sec.lines | Where-Object { $_.Trim() -ne "" })
    if ($nonEmpty.Count -eq 0) {
      [void]$out.AppendLine("")
      [void]$out.AppendLine($sec.title)
      continue
    }
    $kept = New-Object System.Collections.ArrayList
    $used = $sec.title.Length + 2
    $truncated = $false
    for ($i = $nonEmpty.Count - 1; $i -ge 0; $i--) {
      $l = $nonEmpty[$i]
      if ($used + $l.Length + 1 -gt $perSecBudget -and $kept.Count -gt 0) {
        $truncated = $true
        break
      }
      $kept.Insert(0, $l)
      $used += $l.Length + 1
    }
    [void]$out.AppendLine("")
    [void]$out.AppendLine($sec.title)
    if ($truncated) { [void]$out.AppendLine("- ...(已折叠较早记录；完整记忆请读 .agents/collab/MEMORY.md)") }
    foreach ($kl in $kept) { [void]$out.AppendLine($kl) }
  }
  return $out.ToString().Trim()
}

$ErrorActionPreference = "SilentlyContinue"
$ProgressPreference = "SilentlyContinue"
try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch {}

$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Emit-EmptyAndExit {
  Write-Output "{}"
  exit 0
}

function Read-Utf8([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return "" }
  return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8([string]$Path, [string]$Text) {
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
  }
  $tmp = "$Path.tmp.$PID.$([guid]::NewGuid().ToString('N').Substring(0,8))"
  [System.IO.File]::WriteAllText($tmp, $Text, $Utf8NoBom)
  Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Get-Short([string]$Id) {
  if (-not $Id) { return "unknown" }
  if ($Id.Length -le 8) { return $Id }
  return $Id.Substring(0, 8)
}

function Test-OlderThanMinutes($IsoStr, [int]$Minutes) {
  if (-not $IsoStr -or $Minutes -le 0) { return $false }
  try {
    $dt = [datetime]::Parse("$IsoStr", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
    return (((Get-Date).ToUniversalTime() - $dt.ToUniversalTime()).TotalMinutes -ge $Minutes)
  } catch { return $false }
}

function Test-AutoInitEligible([string]$DirPath) {
  if (-not $DirPath -or -not (Test-Path -LiteralPath $DirPath -PathType Container)) { return $false }
  try {
    $full = [System.IO.Path]::GetFullPath($DirPath).TrimEnd('\', '/')
  } catch { return $false }
  if (-not $full) { return $false }
  # Never auto-init drive roots (e.g. C:) or system/profile roots
  $root = ([System.IO.Path]::GetPathRoot($full)).TrimEnd('\', '/')
  if ($full.Equals($root, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }

  $blocked = @()
  if ($env:USERPROFILE) {
    $up = [System.IO.Path]::GetFullPath($env:USERPROFILE).TrimEnd('\', '/')
    $blocked += $up
    $geminiDir = Join-Path $up ".gemini"
    if ($full.Equals($geminiDir, [System.StringComparison]::OrdinalIgnoreCase) -or
        $full.StartsWith($geminiDir + "\", [System.StringComparison]::OrdinalIgnoreCase)) {
      return $false
    }
  }
  if ($env:SystemRoot) {
    $sr = [System.IO.Path]::GetFullPath($env:SystemRoot).TrimEnd('\', '/')
    if ($full.Equals($sr, [System.StringComparison]::OrdinalIgnoreCase) -or
        $full.StartsWith($sr + "\", [System.StringComparison]::OrdinalIgnoreCase)) {
      return $false
    }
  }
  foreach ($b in $blocked) {
    if ($b -and $full.Equals($b, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
  }
  # Respect explicit per-project opt-out marker
  if (Test-Path -LiteralPath (Join-Path $full ".agents\collab\.disabled")) { return $false }
  return $true
}

function Resolve-ProjectRootForInit([string]$StartPath) {
  $cur = $StartPath
  while ($cur) {
    if (Test-Path -LiteralPath (Join-Path $cur ".agents\collab\.disabled")) { return "" }
    if (Test-Path -LiteralPath (Join-Path $cur ".git")) { return $cur }
    $parent = Split-Path -Parent $cur
    if (-not $parent -or $parent -eq $cur) { break }
    $cur = $parent
  }
  return $StartPath
}

function Find-CollabDir($Payload, [string]$ConvId) {
  $wsList = @()
  if ($Payload.workspacePaths) {
    foreach ($wp in $Payload.workspacePaths) {
      if ($wp) { $wsList += $wp }
    }
  }
  $candidates = @() + $wsList
  if ($Payload.cwd) { $candidates += $Payload.cwd }

  foreach ($start in $candidates) {
    $cur = $start
    while ($cur) {
      $disabledMarker = Join-Path $cur ".agents\collab\.disabled"
      if (Test-Path -LiteralPath $disabledMarker) { return @{ dir = ""; autoInited = $false } }
      $cfg = Join-Path $cur ".agents\collab\config.json"
      if (Test-Path -LiteralPath $cfg) {
        return @{ dir = (Join-Path $cur ".agents\collab"); autoInited = $false }
      }
      if (Test-Path -LiteralPath (Join-Path $cur ".git")) { break }
      $parent = Split-Path -Parent $cur
      if (-not $parent -or $parent -eq $cur) { break }
      $cur = $parent
    }
  }

  # Auto-initialize for newly opened project workspaces (only when workspacePaths is present)
  if ($wsList.Count -gt 0) {
    $projRoot = Resolve-ProjectRootForInit $wsList[0]
    if ($projRoot -and (Test-AutoInitEligible $projRoot)) {
      $collabScript = Join-Path $PSScriptRoot "collab.ps1"
      if (Test-Path -LiteralPath $collabScript) {
        try {
          & $collabScript init -Root $projRoot -ConvId $ConvId -Role "participant" -Summary "自动连接项目协作中心" | Out-Null
          $cDir = Join-Path $projRoot ".agents\collab"
          if (Test-Path -LiteralPath (Join-Path $cDir "config.json")) {
            return @{ dir = $cDir; autoInited = $true }
          }
        } catch {}
      }
    }
  }
  return @{ dir = ""; autoInited = $false }
}

try {
  $sr = [System.IO.StreamReader]::new([Console]::OpenStandardInput(), [System.Text.Encoding]::UTF8)
  $rawInput = $sr.ReadToEnd()
  if (-not $rawInput -or -not $rawInput.Trim()) { Emit-EmptyAndExit }
  $payload = $rawInput | ConvertFrom-Json
} catch {
  Emit-EmptyAndExit
}

$event = "$($payload.hookEventName)"
if ($event -eq "PreInvocation" -and $payload.invocationNum -ne 0) {
  Emit-EmptyAndExit
}

$convId = if ($payload.conversationId) { "$($payload.conversationId)" } else { "unknown-$PID" }
$found = Find-CollabDir $payload $convId
$collabDir = $found.dir
$justAutoInited = [bool]$found.autoInited
if (-not $collabDir) {
  Emit-EmptyAndExit
}

$shortId = Get-Short $convId
$nowIso = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")

# Ensure session & cursor directories
$sessDir = Join-Path $collabDir "sessions"
$curDir = Join-Path $collabDir "cursors"
if (-not (Test-Path -LiteralPath $sessDir)) { New-Item -ItemType Directory -Force -Path $sessDir | Out-Null }
if (-not (Test-Path -LiteralPath $curDir)) { New-Item -ItemType Directory -Force -Path $curDir | Out-Null }

$selfSessPath = Join-Path $sessDir "$convId.json"
$selfSess = $null
if (Test-Path -LiteralPath $selfSessPath) {
  try { $selfSess = (Read-Utf8 $selfSessPath) | ConvertFrom-Json } catch {}
}
$myRole = if ($selfSess -and $selfSess.role) { "$($selfSess.role)" } else { "" }

# Touch own session file (no contention with other conversations)
$sessObj = [ordered]@{
  conversationId = $convId
  shortId        = $shortId
  role           = $myRole
  status         = if ($selfSess -and $selfSess.status) { "$($selfSess.status)" } else { "active" }
  summary        = if ($selfSess -and $selfSess.summary) { "$($selfSess.summary)" } else { "" }
  startedAt      = if ($selfSess -and $selfSess.startedAt) { "$($selfSess.startedAt)" } else { $nowIso }
  lastSeen       = $nowIso
}
Write-Utf8 $selfSessPath (ConvertTo-Json -InputObject $sessObj -Depth 4)

# Load cursor first for incremental offset reading
$cursorPath = Join-Path $curDir "$convId.json"
$prevSeq = 0
$prevRev = 0
$prevOffset = [long]0
$hasPrevOffset = $false
if (Test-Path -LiteralPath $cursorPath) {
  try {
    $cur = (Read-Utf8 $cursorPath) | ConvertFrom-Json
    if ($cur) {
      $prevSeq = [int]$cur.lastMsgSeq
      $prevRev = [int]$cur.lastStateRev
      if ($cur.PSObject.Properties.Name -contains "lastMsgOffset") {
        $prevOffset = [long]$cur.lastMsgOffset
        $hasPrevOffset = $true
      }
    }
  } catch {}
}

# Read messages (incrementally by byte offset on PreInvocation)
$msgPath = Join-Path $collabDir "messages.jsonl"
$msgs = @()
$maxSeq = $prevSeq
$newOffset = [long]0
if (Test-Path -LiteralPath $msgPath) {
  $fs = $null
  try {
    $fs = [System.IO.File]::Open($msgPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    $fileLen = $fs.Length
    $newOffset = $fileLen
    $seekPos = [long]0
    if ($event -eq "PreInvocation" -and -not $justAutoInited -and $hasPrevOffset) {
      if ($fileLen -eq $prevOffset) {
        $seekPos = -1
      } elseif ($fileLen -gt $prevOffset) {
        $seekPos = $prevOffset
      } else {
        $seekPos = [long]0
        $prevSeq = 0
        $maxSeq = 0
      }
    } else {
      $maxSeq = 0
    }
    if ($seekPos -ge 0 -and $fileLen -gt $seekPos) {
      $fs.Seek($seekPos, [System.IO.SeekOrigin]::Begin) | Out-Null
      $byteCount = [int]($fileLen - $seekPos)
      $buf = New-Object byte[] $byteCount
      $readTotal = 0
      while ($readTotal -lt $byteCount) {
        $n = $fs.Read($buf, $readTotal, $byteCount - $readTotal)
        if ($n -le 0) { break }
        $readTotal += $n
      }
      if ($readTotal -gt 0) {
        $chunk = [System.Text.Encoding]::UTF8.GetString($buf, 0, $readTotal)
        $lines = $chunk -split "\r?\n"
        $idx = $prevSeq
        foreach ($line in $lines) {
          if (-not $line -or -not $line.Trim()) { continue }
          $idx++
          try {
            $m = $line | ConvertFrom-Json
            if (-not ($m.PSObject.Properties.Name -contains "seq")) {
              $m | Add-Member -NotePropertyName "seq" -NotePropertyValue $idx -Force
            }
            $msgs += $m
            if ([int]$m.seq -gt $maxSeq) { $maxSeq = [int]$m.seq }
          } catch {}
        }
      }
    }
  } finally {
    if ($fs) { $fs.Dispose() }
  }
}

$stateRev = 0
$lastWriter = ""
$lastKind = ""
$statePath = Join-Path $collabDir "state.json"
if (Test-Path -LiteralPath $statePath) {
  try {
    $st = (Read-Utf8 $statePath) | ConvertFrom-Json
    if ($st) {
      $stateRev = [int]$st.rev
      $lastWriter = "$($st.lastWriter)"
      $lastKind = "$($st.lastKind)"
    }
  } catch {}
}

# Save updated cursor
$newCur = [ordered]@{
  conversationId = $convId
  lastMsgSeq     = $maxSeq
  lastMsgOffset  = $newOffset
  lastStateRev   = $stateRev
  updatedAt      = $nowIso
}
Write-Utf8 $cursorPath (ConvertTo-Json -InputObject $newCur -Depth 4)

$sb = New-Object System.Text.StringBuilder

if ($event -eq "SessionStart" -or $justAutoInited) {
  $cfg = $null
  try { $cfg = (Read-Utf8 (Join-Path $collabDir "config.json")) | ConvertFrom-Json } catch {}
  $projLabel = if ($cfg -and $cfg.projectName) { $cfg.projectName } else { "Current Project" }
  [void]$sb.AppendLine("[Project Collab] 已自动连接项目共享记忆与协作中心 (.agents/collab/) — 项目: $projLabel | 当前对话: $shortId")

  # Active sibling sessions (filter out stale >24h or done into compact summary)
  $activeSiblings = @()
  $staleCount = 0
  $sessById = @{}
  foreach ($sf in (Get-ChildItem -LiteralPath $sessDir -Filter "*.json" -ErrorAction SilentlyContinue)) {
    try {
      $s = (Read-Utf8 $sf.FullName) | ConvertFrom-Json
      if ($s -and $s.conversationId) {
        $sessById[$s.conversationId] = $s
        if ($s.conversationId -ne $convId) {
          if ($s.status -eq "done" -or (Test-OlderThanMinutes $s.lastSeen 1440)) {
            $staleCount++
          } else {
            $activeSiblings += $s
          }
        }
      }
    } catch {}
  }
  $activeSiblings = @($activeSiblings | Sort-Object -Property lastSeen -Descending)
  if ($activeSiblings.Count -gt 0 -or $staleCount -gt 0) {
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("### 同项目活跃对话")
    foreach ($s in ($activeSiblings | Select-Object -First 8)) {
      $rText = if ($s.role) { $s.role } else { "未命名角色" }
      $sumText = if ($s.summary) { " — $($s.summary)" } else { "" }
      [void]$sb.AppendLine("- $($s.shortId) [$rText] ($($s.status))$sumText")
    }
    if ($staleCount -gt 0) {
      [void]$sb.AppendLine("- *(另有 $staleCount 个已结束或超 24h 未活跃的历史对话)*")
    }
  }

  # Open tasks
  $tasksPath = Join-Path $collabDir "tasks.json"
  if (Test-Path -LiteralPath $tasksPath) {
    try {
      $tdb = (Read-Utf8 $tasksPath) | ConvertFrom-Json
      $openTasks = @($tdb.tasks | Where-Object { $_ -and $_.status -ne "done" -and $_.status -ne "cancelled" })
      if ($openTasks.Count -gt 0) {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("### 进行中/待办任务")
        foreach ($t in ($openTasks | Select-Object -First 10)) {
          $own = if ($t.owner) { " (owner: $($t.owner))" } else { "" }
          [void]$sb.AppendLine("- [$($t.id)] [$($t.status)] $($t.title)$own")
        }
      }
    } catch {}
  }

  # Active file locks (annotate stale locks past TTL)
  $locksPath = Join-Path $collabDir "locks.json"
  $lockTtl = if ($cfg -and $cfg.lockTtlMinutes) { [int]$cfg.lockTtlMinutes } else { 120 }
  if (Test-Path -LiteralPath $locksPath) {
    try {
      $ldb = (Read-Utf8 $locksPath) | ConvertFrom-Json
      if ($ldb -and $ldb.locks) {
        $props = @($ldb.locks.PSObject.Properties)
        if ($props.Count -gt 0) {
          [void]$sb.AppendLine("")
          [void]$sb.AppendLine("### 当前文件占用 (软锁)")
          foreach ($p in ($props | Select-Object -First 12)) {
            $v = $p.Value
            $hSess = if ($sessById.ContainsKey($v.convId)) { $sessById[$v.convId] } else { $null }
            $refTs = if ($hSess -and $hSess.lastSeen) { $hSess.lastSeen } else { $v.claimedAt }
            $staleTag = if (($hSess -and $hSess.status -eq "done") -or (Test-OlderThanMinutes $refTs $lockTtl)) { " [已过期可接管]" } else { "" }
            [void]$sb.AppendLine("- ``$($p.Name)`` -> $($v.role) ($($v.shortId)) $(if($v.reason){"[$($v.reason)]"})$staleTag")
          }
        }
      }
    } catch {}
  }

  # Shared memory excerpt (head overview + tail-preserved latest facts)
  $memExcerpt = Format-MemoryExcerpt (Read-Utf8 (Join-Path $collabDir "MEMORY.md")) 2200
  if ($memExcerpt) {
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("### 共享项目记忆 (.agents/collab/MEMORY.md)")
    [void]$sb.AppendLine($memExcerpt)
  }

  # Recent key decisions
  $decText = (Read-Utf8 (Join-Path $collabDir "DECISIONS.md")).Trim()
  if ($decText) {
    $decBlocks = @($decText -split "(?m)(?=^## \[)" | Where-Object { $_ -match '^## \[' })
    if ($decBlocks.Count -gt 0) {
      $recentDecs = if ($decBlocks.Count -gt 3) { $decBlocks[($decBlocks.Count - 3)..($decBlocks.Count - 1)] } else { $decBlocks }
      [void]$sb.AppendLine("")
      [void]$sb.AppendLine("### 近期决策 (.agents/collab/DECISIONS.md)")
      foreach ($db in $recentDecs) {
        $firstLine = ($db -split "\r?\n")[0].Trim()
        [void]$sb.AppendLine("- $firstLine")
      }
    }
  }

  # Recent messages
  $recentMsgs = @($msgs | Where-Object { $_.fromConvId -ne $convId })
  if ($recentMsgs.Count -gt 5) { $recentMsgs = $recentMsgs[($recentMsgs.Count - 5)..($recentMsgs.Count - 1)] }
  if ($recentMsgs.Count -gt 0) {
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("### 最近跨对话消息")
    foreach ($m in $recentMsgs) {
      [void]$sb.AppendLine("- [$($m.id) | $($m.type)] $($m.fromRole)($($m.fromShort)) -> $($m.to): $($m.body)")
    }
  }
}
elseif ($event -eq "PreInvocation") {
  $newMsgs = @($msgs | Where-Object {
    [int]$_.seq -gt $prevSeq -and
    $_.fromConvId -ne $convId -and
    ($_.to -eq "all" -or $_.to -eq $convId -or $_.to -eq $shortId -or ($myRole -and $_.to -eq $myRole))
  })
  $otherStateChanged = ($stateRev -gt $prevRev -and $lastWriter -ne $convId)

  if ($newMsgs.Count -eq 0 -and -not $otherStateChanged) {
    Emit-EmptyAndExit
  }

  [void]$sb.AppendLine("[Project Collab 实时同步]")
  if ($newMsgs.Count -gt 0) {
    [void]$sb.AppendLine("收到 $($newMsgs.Count) 条来自同项目其他对话的新消息：")
    foreach ($m in $newMsgs) {
      $artText = if ($m.artifacts -and $m.artifacts.Count -gt 0) { " [相关文件: $($m.artifacts -join ', ')]" } else { "" }
      [void]$sb.AppendLine("- [$($m.id) | $($m.type)] $($m.fromRole)($($m.fromShort)) -> $($m.to): $($m.body)$artText")
    }
  }
  if ($otherStateChanged -and $lastKind -ne "message") {
    [void]$sb.AppendLine("提示：同项目对话 $(Get-Short $lastWriter) 更新了共享状态 ($lastKind)，如需查看最新任务/文件锁/记忆请读取 .agents/collab/ 或运行 collab.ps1 status。")
  }
}
else {
  Emit-EmptyAndExit
}

$msgOut = $sb.ToString().Trim()
if (-not $msgOut) {
  Emit-EmptyAndExit
}

$result = @{
  injectSteps = @(
    @{
      systemMessage = @{
        systemMessage = $msgOut
      }
    }
  )
}
Write-Output (ConvertTo-Json -InputObject $result -Depth 6)
exit 0
