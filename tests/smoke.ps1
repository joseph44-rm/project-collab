$ErrorActionPreference = "Stop"
$pluginDir = Split-Path -Parent $PSScriptRoot
$collab = Join-Path $pluginDir "scripts\collab.ps1"
$hook = Join-Path $pluginDir "scripts\hook.ps1"
$mcpScript = Join-Path $pluginDir "scripts\collab_mcp.ps1"
$testProj = Join-Path ([System.IO.Path]::GetTempPath()) ("project-collab-smoke-" + [guid]::NewGuid().ToString("N").Substring(0, 8))

function Assert-True($cond, $msg) {
  if (-not $cond) { throw "ASSERTION FAILED: $msg" }
}

function Invoke-Hook($jsonObj) {
  $jsonStr = ConvertTo-Json -InputObject $jsonObj -Depth 6 -Compress
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = "powershell.exe"
  $psi.Arguments = "-NoProfile -NonInteractive -InputFormat Text -ExecutionPolicy Bypass -File `"$hook`""
  $psi.WorkingDirectory = $pluginDir
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.UseShellExecute = $false
  $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $p = [System.Diagnostics.Process]::Start($psi)
  $bytes = ([System.Text.UTF8Encoding]::new($false)).GetBytes($jsonStr)
  $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
  $p.StandardInput.BaseStream.Flush()
  $p.StandardInput.Close()
  $out = $p.StandardOutput.ReadToEnd()
  $err = $p.StandardError.ReadToEnd()
  $p.WaitForExit()
  if ($p.ExitCode -ne 0) { throw "Hook exited $($p.ExitCode): $err" }
  return ($out | ConvertFrom-Json)
}

try {
  New-Item -ItemType Directory -Force -Path $testProj | Out-Null

  Write-Output "1. Validating manifests, PowerShell syntax, and UTF-8 encoding..."
  $pj = Get-Content -Raw -Encoding UTF8 (Join-Path $pluginDir "plugin.json") | ConvertFrom-Json
  Assert-True ($pj.name -eq "project-collab") "plugin.json name"
  $hj = Get-Content -Raw -Encoding UTF8 (Join-Path $pluginDir "hooks.json") | ConvertFrom-Json
  Assert-True ($null -ne $hj."project-collab-sync".SessionStart) "hooks.json SessionStart"
  Assert-True ($null -ne $hj."project-collab-sync".PreInvocation) "hooks.json PreInvocation"
  $mj = Get-Content -Raw -Encoding UTF8 (Join-Path $pluginDir "mcp_config.json") | ConvertFrom-Json
  Assert-True ($null -ne $mj.mcpServers.project_collab) "mcp_config.json project_collab"

  foreach ($psFile in @($collab, $hook, $mcpScript, $PSCommandPath)) {
    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($psFile, [ref]$tokens, [ref]$parseErrors) | Out-Null
    Assert-True ($parseErrors.Count -eq 0) "Syntax error in ${psFile}: $($parseErrors -join '; ')"
  }

  foreach ($jsonFile in @((Join-Path $pluginDir "plugin.json"), (Join-Path $pluginDir "hooks.json"), (Join-Path $pluginDir "mcp_config.json"))) {
    $rawBytes = [System.IO.File]::ReadAllBytes($jsonFile)
    $hasBom = ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF)
    Assert-True (-not $hasBom) "JSON file must not have UTF-8 BOM: $jsonFile"
  }

  Write-Output "2. Testing hook guardrails (empty workspace / .disabled) and auto-init..."
  $resNoWs = Invoke-Hook @{ conversationId = "conv-no-ws"; workspacePaths = @(); cwd = $testProj; hookEventName = "SessionStart" }
  Assert-True ($null -eq $resNoWs.injectSteps) "Should not auto-init when workspacePaths is empty"

  $disabledProj = Join-Path $testProj "opted-out"
  New-Item -ItemType Directory -Force -Path (Join-Path $disabledProj ".agents\collab") | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $disabledProj ".agents\collab\.disabled"), "")
  $resDisabled = Invoke-Hook @{ conversationId = "conv-optout"; workspacePaths = @($disabledProj); hookEventName = "SessionStart" }
  Assert-True ($null -eq $resDisabled.injectSteps) "Should skip when .disabled marker exists"

  $autoProj = Join-Path $testProj "auto-git-proj"
  New-Item -ItemType Directory -Force -Path $autoProj | Out-Null
  git init $autoProj | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $autoProj "README.md"), "# Awesome Auto App`nDemo readme", [System.Text.UTF8Encoding]::new($false))
  [System.IO.File]::WriteAllText((Join-Path $autoProj "package.json"), '{"name":"awesome-auto-app","description":"Auto profile test","scripts":{"test":"jest","build":"tsc"}}', [System.Text.UTF8Encoding]::new($false))
  $resAuto = Invoke-Hook @{ conversationId = "conv-auto1111"; workspacePaths = @($autoProj); hookEventName = "SessionStart" }
  Assert-True ($null -ne $resAuto.injectSteps) "Auto-init should inject SessionStart briefing on brand new project"
  Assert-True (Test-Path -LiteralPath (Join-Path $autoProj ".agents\collab\config.json")) "Auto-init must create config.json"
  $autoMem = Get-Content -Raw -Encoding UTF8 (Join-Path $autoProj ".agents\collab\MEMORY.md")
  Assert-True ($autoMem -match "Awesome Auto App" -and $autoMem -match "awesome-auto-app") "Auto-init should auto-profile README and package.json into MEMORY.md"
  $gitDirty = (git -C $autoProj status --short) -join "`n"
  Assert-True (-not ($gitDirty -match '\.agents')) "Auto-init .gitignore must ignore .agents/collab (got: $gitDirty)"

  Write-Output "3. Testing collab.ps1 init, memory, decisions, tasks, locks, and messages..."
  & $collab init -Root $testProj -ProjectName "DemoProj" -ConvId "conv-aaaa1111" -Role "slides" | Out-Null
  $memInitText = Get-Content -Raw -Encoding UTF8 (Join-Path $testProj ".agents\collab\MEMORY.md")
  Assert-True (-not ($memInitText -match '\$wsRoot')) "MEMORY.md should expand workspace path"

  $regObj = (& $collab register -Root $testProj -ConvId "conv-aaaa1111" -Role "slides" -Summary "重构PPT") | ConvertFrom-Json
  Assert-True ($regObj.role -eq "slides") "register should return JSON with role"
  & $collab remember -Root $testProj -ConvId "conv-aaaa1111" -Text "PPT共有12页，第3页讲原理" | Out-Null
  & $collab decide -Root $testProj -ConvId "conv-aaaa1111" -Decision "统一使用深色科技风" -Rationale "现场投影更清晰" | Out-Null

  $t1Obj = (& $collab task-add -Root $testProj -ConvId "conv-aaaa1111" -Title "更新第3页图示" -Assign "slides" -Files "deck.pptx") | ConvertFrom-Json
  Assert-True ($t1Obj.id -eq "T-1") "task-add should return T-1 JSON"
  $tRaw1 = Get-Content -Raw -Encoding UTF8 (Join-Path $testProj ".agents\collab\tasks.json")
  Assert-True ($tRaw1 -match '"tasks"\s*:\s*\[') "tasks.json with 1 item must remain JSON array"

  & $collab task-add -Root $testProj -ConvId "conv-aaaa1111" -Title "同步提词卡" -Assign "script" -DependsOn "T-1" | Out-Null
  & $collab task-update -Root $testProj -ConvId "conv-aaaa1111" -Id "T-1" -Status "in_progress" | Out-Null

  & $collab claim -Root $testProj -ConvId "conv-aaaa1111" -Paths "deck.pptx" -Reason "编辑第3页" | Out-Null
  $null = cmd /c "powershell -NoProfile -ExecutionPolicy Bypass -File `"$collab`" claim -Root `"$testProj`" -ConvId `"conv-bbbb2222`" -Paths `"deck.pptx`" 2>&1"
  Assert-True ($LASTEXITCODE -eq 2) "Conflict should exit with code 2 (got $LASTEXITCODE)"

  & $collab send -Root $testProj -ConvId "conv-aaaa1111" -To "all" -Type "handoff" -Body "第3页结构已定，请同步提词卡" -Artifacts "deck.pptx" | Out-Null

  Write-Output "4. Testing SessionStart hook for sibling conversation..."
  $resStart = Invoke-Hook @{ conversationId = "conv-bbbb2222"; workspacePaths = @($testProj); hookEventName = "SessionStart" }
  $msgStart = $resStart.injectSteps[0].systemMessage.systemMessage
  Assert-True ($msgStart -match "DemoProj") "SessionStart missing projectName"
  Assert-True ($msgStart -match "PPT共有12页") "SessionStart missing MEMORY.md"
  Assert-True ($msgStart -match "T-1") "SessionStart missing task T-1"
  Assert-True ($msgStart -match "deck\.pptx") "SessionStart missing lock"
  Assert-True ($msgStart -match "第3页结构已定") "SessionStart missing recent message"

  Write-Output "5. Testing PreInvocation deduplication & mid-turn gating..."
  $resPre0 = Invoke-Hook @{ conversationId = "conv-bbbb2222"; workspacePaths = @($testProj); hookEventName = "PreInvocation"; invocationNum = 0 }
  Assert-True ($null -eq $resPre0.injectSteps) "PreInvocation right after SessionStart should be empty"

  & $collab send -Root $testProj -ConvId "conv-aaaa1111" -To "conv-bbbb2222" -Type "question" -Body "提词卡改好了吗？" | Out-Null

  $resPreMid = Invoke-Hook @{ conversationId = "conv-bbbb2222"; workspacePaths = @($testProj); hookEventName = "PreInvocation"; invocationNum = 1 }
  Assert-True ($null -eq $resPreMid.injectSteps) "PreInvocation invocationNum=1 must not inject"

  $resPreNew = Invoke-Hook @{ conversationId = "conv-bbbb2222"; workspacePaths = @($testProj); hookEventName = "PreInvocation"; invocationNum = 0 }
  $msgNew = $resPreNew.injectSteps[0].systemMessage.systemMessage
  Assert-True ($msgNew -match "提词卡改好了吗") "PreInvocation should deliver unread message"

  $resPreDup = Invoke-Hook @{ conversationId = "conv-bbbb2222"; workspacePaths = @($testProj); hookEventName = "PreInvocation"; invocationNum = 0 }
  Assert-True ($null -eq $resPreDup.injectSteps) "PreInvocation must not re-deliver read message"

  Write-Output "6. Testing release & status..."
  $relOut = & $collab release -Root $testProj -ConvId "conv-aaaa1111" -All
  Assert-True ($relOut -match "deck\.pptx") "release -All should list released file (got: $relOut)"
  $stJson = & $collab status -Root $testProj -ConvId "conv-bbbb2222" | ConvertFrom-Json
  Assert-True ($stJson.sessions.Count -eq 2) "Should have 2 sessions"

  Write-Output "7. Testing tail-preserving memory excerpt & compact-memory..."
  for ($i = 1; $i -le 30; $i++) {
    & $collab remember -Root $testProj -ConvId "conv-aaaa1111" -Text ("Long fact #$i " + ("x" * 70)) | Out-Null
  }
  $resTail = Invoke-Hook @{ conversationId = "conv-cccc3333"; workspacePaths = @($testProj); hookEventName = "SessionStart" }
  $msgTail = $resTail.injectSteps[0].systemMessage.systemMessage
  Assert-True ($msgTail -match "Long fact #30") "SessionStart must preserve newest memory entries at tail"
  Assert-True ($msgTail -match "统一使用深色科技风") "SessionStart must surface recent DECISIONS.md entries"

  $compactOut = & $collab compact-memory -Root $testProj -ConvId "conv-aaaa1111" -KeepPerSection 5
  Assert-True ($compactOut -match "Archived 26") "compact-memory should archive 26 of 31 entries (got: $compactOut)"
  $memAfter = Get-Content -Raw -Encoding UTF8 (Join-Path $testProj ".agents\collab\MEMORY.md")
  Assert-True ($memAfter -match "Long fact #30" -and -not ($memAfter -match "Long fact #1 ")) "MEMORY.md should keep newest 5 and archive #1"

  Write-Output "8. Testing stale-lock TTL reclamation & stale session pruning..."
  & $collab claim -Root $testProj -ConvId "conv-stale999" -Paths "stale.ts" -Reason "abandoned work" | Out-Null
  $staleSessPath = Join-Path $testProj ".agents\collab\sessions\conv-stale999.json"
  $staleSessObj = [ordered]@{
    conversationId = "conv-stale999"
    shortId        = "conv-sta"
    role           = "ghost"
    status         = "active"
    summary        = "closed tab"
    startedAt      = (Get-Date).ToUniversalTime().AddHours(-48).ToString("yyyy-MM-ddTHH:mm:ssZ")
    lastSeen       = (Get-Date).ToUniversalTime().AddHours(-48).ToString("yyyy-MM-ddTHH:mm:ssZ")
  }
  [System.IO.File]::WriteAllText($staleSessPath, ($staleSessObj | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
  $reclaimOut = (& $collab claim -Root $testProj -ConvId "conv-bbbb2222" -Paths "stale.ts" -Reason "takeover") -join "`n"
  Assert-True ($reclaimOut -match "Reclaimed stale lock") "Should auto-reclaim lock from >120m stale session (got: $reclaimOut)"

  $resPruneSess = Invoke-Hook @{ conversationId = "conv-dddd4444"; workspacePaths = @($testProj); hookEventName = "SessionStart" }
  $msgPruneSess = $resPruneSess.injectSteps[0].systemMessage.systemMessage
  Assert-True ($msgPruneSess -match "已结束或超 24h 未活跃") "SessionStart should collapse 48h-old session into stale count"

  Write-Output "9. Testing incremental byte-offset message cursor..."
  $curD = Get-Content -Raw -Encoding UTF8 (Join-Path $testProj ".agents\collab\cursors\conv-dddd4444.json") | ConvertFrom-Json
  Assert-True ($curD.lastMsgOffset -gt 0) "Cursor should record lastMsgOffset > 0"
  & $collab send -Root $testProj -ConvId "conv-aaaa1111" -To "all" -Type "info" -Body "增量字节读取验证消息" | Out-Null
  $resInc = Invoke-Hook @{ conversationId = "conv-dddd4444"; workspacePaths = @($testProj); hookEventName = "PreInvocation"; invocationNum = 0 }
  $msgInc = $resInc.injectSteps[0].systemMessage.systemMessage
  Assert-True ($msgInc -match "增量字节读取验证消息") "PreInvocation should read newly appended message via byte offset"

  Write-Output "10. Testing MCP server stdio JSON-RPC..."
  $rpcReqs = @(
    (@{ jsonrpc = "2.0"; id = 1; method = "initialize"; params = @{ protocolVersion = "2025-03-26" } } | ConvertTo-Json -Compress),
    (@{ jsonrpc = "2.0"; id = 2; method = "tools/list" } | ConvertTo-Json -Compress),
    (@{ jsonrpc = "2.0"; id = 3; method = "tools/call"; params = @{ name = "collab_remember"; arguments = @{ text = "MCP服务器验证记忆"; workspaceRoot = $testProj; conversationId = "conv-mcp1" } } } | ConvertTo-Json -Compress -Depth 5),
    (@{ jsonrpc = "2.0"; id = 4; method = "tools/call"; params = @{ name = "collab_lock"; arguments = @{ action = "claim"; paths = "mcp-file.ts"; reason = "MCP测试"; workspaceRoot = $testProj; conversationId = "conv-mcp1" } } } | ConvertTo-Json -Compress -Depth 5),
    (@{ jsonrpc = "2.0"; id = 5; method = "tools/call"; params = @{ name = "collab_lock"; arguments = @{ action = "claim"; paths = "mcp-file.ts"; workspaceRoot = $testProj; conversationId = "conv-mcp2" } } } | ConvertTo-Json -Compress -Depth 5),
    (@{ jsonrpc = "2.0"; id = 6; method = "tools/call"; params = @{ name = "collab_status"; arguments = @{ workspaceRoot = $testProj; conversationId = "conv-mcp1" } } } | ConvertTo-Json -Compress -Depth 5)
  ) -join "`n"
  $psiMcp = New-Object System.Diagnostics.ProcessStartInfo
  $psiMcp.FileName = "powershell.exe"
  $psiMcp.Arguments = "-NoProfile -NonInteractive -InputFormat Text -ExecutionPolicy Bypass -File `"$mcpScript`""
  $psiMcp.RedirectStandardInput = $true
  $psiMcp.RedirectStandardOutput = $true
  $psiMcp.RedirectStandardError = $true
  $psiMcp.UseShellExecute = $false
  $psiMcp.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $pMcp = [System.Diagnostics.Process]::Start($psiMcp)
  $mcpBytes = ([System.Text.UTF8Encoding]::new($false)).GetBytes($rpcReqs + "`n")
  $pMcp.StandardInput.BaseStream.Write($mcpBytes, 0, $mcpBytes.Length)
  $pMcp.StandardInput.BaseStream.Flush()
  $pMcp.StandardInput.Close()
  $mcpOut = $pMcp.StandardOutput.ReadToEnd()
  $mcpErr = $pMcp.StandardError.ReadToEnd()
  $pMcp.WaitForExit()
  Assert-True ($pMcp.ExitCode -eq 0) "MCP server exited $($pMcp.ExitCode): $mcpErr"
  $rpcResps = @($mcpOut -split "\r?\n" | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
  Assert-True ($rpcResps.Count -eq 6) "Expected 6 MCP responses, got $($rpcResps.Count)"
  Assert-True ($rpcResps[1].result.tools.Count -eq 8) "Expected 8 MCP tools, got $($rpcResps[1].result.tools.Count)"
  Assert-True (-not $rpcResps[2].result.isError) "collab_remember via MCP failed"
  Assert-True ([bool]$rpcResps[4].result.isError) "MCP lock conflict should return isError=true without crashing server"
  Assert-True (-not $rpcResps[5].result.isError) "MCP server should remain alive after lock conflict"

  Write-Output "ALL SMOKE TESTS PASSED!"
} finally {
  if (Test-Path -LiteralPath $testProj) {
    Remove-Item -Recurse -Force -LiteralPath $testProj -ErrorAction SilentlyContinue
  }
}
