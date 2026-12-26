$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
try { [Console]::InputEncoding  = [System.Text.Encoding]::UTF8 } catch {}
try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch {}

$PluginRoot = Split-Path -Parent $PSScriptRoot
$CollabScript = Join-Path $PluginRoot "scripts\collab.ps1"
$ServerVersion = "1.1.0"

function Write-Rpc($Obj) {
  $json = ConvertTo-Json -InputObject $Obj -Compress -Depth 12
  [Console]::Out.WriteLine($json)
  [Console]::Out.Flush()
}

function Quote-Arg([string]$Val) {
  return '"' + ($Val -replace '"', '\"') + '"'
}

function Invoke-CollabCli([string[]]$CliArgs) {
  $argStr = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (Quote-Arg $CollabScript)
  foreach ($a in $CliArgs) {
    $argStr += " " + (Quote-Arg $a)
  }
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = "powershell.exe"
  $psi.Arguments = $argStr
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.UseShellExecute = $false
  $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
  $p = [System.Diagnostics.Process]::Start($psi)
  $out = $p.StandardOutput.ReadToEnd()
  $err = $p.StandardError.ReadToEnd()
  $p.WaitForExit()
  return [pscustomobject]@{
    exitCode = $p.ExitCode
    stdout   = $out.Trim()
    stderr   = $err.Trim()
  }
}

function Get-ArgStr($ToolArgs, [string]$Key, [string]$Default = "") {
  if ($null -ne $ToolArgs -and $ToolArgs.PSObject.Properties[$Key]) {
    $v = $ToolArgs.$Key
    if ($null -ne $v -and "$v" -ne "") { return [string]$v }
  }
  return $Default
}

function Add-OptArg([System.Collections.ArrayList]$List, [string]$Flag, $Value) {
  if ($null -ne $Value -and "$Value" -ne "") {
    [void]$List.Add($Flag)
    [void]$List.Add([string]$Value)
  }
}

while ($true) {
  $line = [Console]::In.ReadLine()
  if ($null -eq $line) { break }
  if ([string]::IsNullOrWhiteSpace($line)) { continue }

  $req = $null
  try { $req = $line | ConvertFrom-Json } catch { continue }
  $id = $req.id
  $method = $req.method
  if ($null -eq $id) { continue }

  try {
    switch ($method) {
      "initialize" {
        $pv = if ($req.params -and $req.params.protocolVersion) { [string]$req.params.protocolVersion } else { "2025-03-26" }
        Write-Rpc @{
          jsonrpc = "2.0"; id = $id
          result  = @{
            protocolVersion = $pv
            capabilities    = @{ tools = @{} }
            serverInfo      = @{ name = "project-collab"; version = $ServerVersion }
          }
        }
      }
      "ping" {
        Write-Rpc @{ jsonrpc = "2.0"; id = $id; result = @{} }
      }
      "tools/list" {
        $wsProp = @{ type = "string"; description = "Optional workspace root path (defaults to cwd)" }
        $cidProp = @{ type = "string"; description = "Optional conversationId override (defaults to ANTIGRAVITY_CONVERSATION_ID)" }
        Write-Rpc @{
          jsonrpc = "2.0"; id = $id
          result  = @{
            tools = @(
              @{
                name = "collab_status"
                description = "Get active sibling conversations, shared tasks, file locks, unread count, and recent messages for the current project."
                inputSchema = @{
                  type = "object"
                  properties = @{ workspaceRoot = $wsProp; conversationId = $cidProp }
                }
              }
              @{
                name = "collab_register"
                description = "Register or update this conversation's role, status (active/idle/blocked/done), and short summary."
                inputSchema = @{
                  type = "object"
                  properties = @{
                    role = @{ type = "string" }
                    status = @{ type = "string"; enum = @("active", "idle", "blocked", "done") }
                    summary = @{ type = "string" }
                    workspaceRoot = $wsProp
                    conversationId = $cidProp
                  }
                }
              }
              @{
                name = "collab_remember"
                description = "Save a concise durable project fact or convention to .agents/collab/MEMORY.md."
                inputSchema = @{
                  type = "object"
                  required = @("text")
                  properties = @{
                    text = @{ type = "string" }
                    section = @{ type = "string"; description = "Section name (default: Shared Facts & Notes)" }
                    role = @{ type = "string" }
                    workspaceRoot = $wsProp
                    conversationId = $cidProp
                  }
                }
              }
              @{
                name = "collab_decide"
                description = "Record a key architectural or project decision and rationale to .agents/collab/DECISIONS.md."
                inputSchema = @{
                  type = "object"
                  required = @("decision")
                  properties = @{
                    decision = @{ type = "string" }
                    rationale = @{ type = "string" }
                    role = @{ type = "string" }
                    workspaceRoot = $wsProp
                    conversationId = $cidProp
                  }
                }
              }
              @{
                name = "collab_task"
                description = "Add, update, or list tasks on the shared project task board (.agents/collab/tasks.json)."
                inputSchema = @{
                  type = "object"
                  required = @("action")
                  properties = @{
                    action = @{ type = "string"; enum = @("add", "update", "list") }
                    id = @{ type = "string"; description = "Task ID (e.g. T-1), required for update" }
                    title = @{ type = "string" }
                    status = @{ type = "string"; enum = @("todo", "in_progress", "blocked", "done", "cancelled") }
                    assign = @{ type = "string" }
                    notes = @{ type = "string" }
                    dependsOn = @{ type = "string"; description = "Comma-separated task IDs" }
                    files = @{ type = "string"; description = "Comma-separated file paths" }
                    workspaceRoot = $wsProp
                    conversationId = $cidProp
                  }
                }
              }
              @{
                name = "collab_lock"
                description = "Claim or release soft file locks to avoid concurrent edit conflicts across conversations."
                inputSchema = @{
                  type = "object"
                  required = @("action")
                  properties = @{
                    action = @{ type = "string"; enum = @("claim", "release") }
                    paths = @{ type = "string"; description = "Comma-separated file paths" }
                    reason = @{ type = "string" }
                    all = @{ type = "boolean"; description = "Release all locks held by this conversation (for release)" }
                    force = @{ type = "boolean" }
                    staleMinutes = @{ type = "integer" }
                    role = @{ type = "string" }
                    workspaceRoot = $wsProp
                    conversationId = $cidProp
                  }
                }
              }
              @{
                name = "collab_message"
                description = "Send a message to sibling conversations (@all, conversationId, or role) or read the inbox."
                inputSchema = @{
                  type = "object"
                  required = @("action")
                  properties = @{
                    action = @{ type = "string"; enum = @("send", "inbox") }
                    body = @{ type = "string"; description = "Message body (required for send)" }
                    to = @{ type = "string"; description = "Target: all, conversationId, or role" }
                    type = @{ type = "string"; enum = @("info", "handoff", "question", "reply", "alert") }
                    artifacts = @{ type = "string"; description = "Comma-separated related file paths" }
                    markRead = @{ type = "boolean" }
                    all = @{ type = "boolean" }
                    limit = @{ type = "integer" }
                    role = @{ type = "string" }
                    workspaceRoot = $wsProp
                    conversationId = $cidProp
                  }
                }
              }
              @{
                name = "collab_maintain"
                description = "Archive older MEMORY.md entries (compact_memory) or prune stale locks and old sessions (prune)."
                inputSchema = @{
                  type = "object"
                  required = @("action")
                  properties = @{
                    action = @{ type = "string"; enum = @("compact_memory", "prune") }
                    keepPerSection = @{ type = "integer" }
                    staleMinutes = @{ type = "integer" }
                    workspaceRoot = $wsProp
                    conversationId = $cidProp
                  }
                }
              }
            )
          }
        }
      }
      "tools/call" {
        $tname = if ($req.params) { [string]$req.params.name } else { "" }
        $ta = if ($req.params -and $req.params.arguments) { $req.params.arguments } else { $null }
        $wsRoot = Get-ArgStr $ta "workspaceRoot"
        $cid = Get-ArgStr $ta "conversationId"
        $cli = New-Object System.Collections.ArrayList

        switch ($tname) {
          "collab_status" {
            [void]$cli.Add("status")
          }
          "collab_register" {
            [void]$cli.Add("register")
            Add-OptArg $cli "-Role" (Get-ArgStr $ta "role")
            Add-OptArg $cli "-Status" (Get-ArgStr $ta "status")
            Add-OptArg $cli "-Summary" (Get-ArgStr $ta "summary")
          }
          "collab_remember" {
            [void]$cli.Add("remember")
            Add-OptArg $cli "-Text" (Get-ArgStr $ta "text")
            Add-OptArg $cli "-Section" (Get-ArgStr $ta "section")
            Add-OptArg $cli "-Role" (Get-ArgStr $ta "role")
          }
          "collab_decide" {
            [void]$cli.Add("decide")
            Add-OptArg $cli "-Decision" (Get-ArgStr $ta "decision")
            Add-OptArg $cli "-Rationale" (Get-ArgStr $ta "rationale")
            Add-OptArg $cli "-Role" (Get-ArgStr $ta "role")
          }
          "collab_task" {
            $act = Get-ArgStr $ta "action"
            switch ($act) {
              "add" {
                [void]$cli.Add("task-add")
                Add-OptArg $cli "-Title" (Get-ArgStr $ta "title")
                Add-OptArg $cli "-Status" (Get-ArgStr $ta "status")
                Add-OptArg $cli "-Assign" (Get-ArgStr $ta "assign")
                Add-OptArg $cli "-Notes" (Get-ArgStr $ta "notes")
                Add-OptArg $cli "-DependsOn" (Get-ArgStr $ta "dependsOn")
                Add-OptArg $cli "-Files" (Get-ArgStr $ta "files")
              }
              "update" {
                [void]$cli.Add("task-update")
                Add-OptArg $cli "-Id" (Get-ArgStr $ta "id")
                Add-OptArg $cli "-Title" (Get-ArgStr $ta "title")
                Add-OptArg $cli "-Status" (Get-ArgStr $ta "status")
                Add-OptArg $cli "-Assign" (Get-ArgStr $ta "assign")
                Add-OptArg $cli "-Notes" (Get-ArgStr $ta "notes")
              }
              "list" {
                [void]$cli.Add("task-list")
                Add-OptArg $cli "-Status" (Get-ArgStr $ta "status")
              }
              default { throw "Unsupported collab_task action: $act" }
            }
          }
          "collab_lock" {
            $act = Get-ArgStr $ta "action"
            if ($act -ne "claim" -and $act -ne "release") { throw "Unsupported collab_lock action: $act" }
            [void]$cli.Add($act)
            Add-OptArg $cli "-Paths" (Get-ArgStr $ta "paths")
            Add-OptArg $cli "-Reason" (Get-ArgStr $ta "reason")
            Add-OptArg $cli "-Role" (Get-ArgStr $ta "role")
            Add-OptArg $cli "-StaleMinutes" (Get-ArgStr $ta "staleMinutes")
            if ($ta -and $ta.PSObject.Properties["all"] -and [bool]$ta.all) { [void]$cli.Add("-All") }
            if ($ta -and $ta.PSObject.Properties["force"] -and [bool]$ta.force) { [void]$cli.Add("-Force") }
          }
          "collab_message" {
            $act = Get-ArgStr $ta "action"
            if ($act -ne "send" -and $act -ne "inbox") { throw "Unsupported collab_message action: $act" }
            [void]$cli.Add($act)
            if ($act -eq "send") {
              Add-OptArg $cli "-Body" (Get-ArgStr $ta "body")
              Add-OptArg $cli "-To" (Get-ArgStr $ta "to")
              Add-OptArg $cli "-Type" (Get-ArgStr $ta "type")
              Add-OptArg $cli "-Artifacts" (Get-ArgStr $ta "artifacts")
              Add-OptArg $cli "-Role" (Get-ArgStr $ta "role")
            } else {
              Add-OptArg $cli "-Limit" (Get-ArgStr $ta "limit")
              Add-OptArg $cli "-Role" (Get-ArgStr $ta "role")
              if ($ta -and $ta.PSObject.Properties["markRead"] -and [bool]$ta.markRead) { [void]$cli.Add("-MarkRead") }
              if ($ta -and $ta.PSObject.Properties["all"] -and [bool]$ta.all) { [void]$cli.Add("-All") }
            }
          }
          "collab_maintain" {
            $act = Get-ArgStr $ta "action"
            if ($act -eq "compact_memory") {
              [void]$cli.Add("compact-memory")
              Add-OptArg $cli "-KeepPerSection" (Get-ArgStr $ta "keepPerSection")
            } elseif ($act -eq "prune") {
              [void]$cli.Add("prune")
              Add-OptArg $cli "-StaleMinutes" (Get-ArgStr $ta "staleMinutes")
            } else {
              throw "Unsupported collab_maintain action: $act"
            }
          }
          default {
            Write-Rpc @{ jsonrpc = "2.0"; id = $id; error = @{ code = -32601; message = "Unknown tool: $tname" } }
            continue
          }
        }

        Add-OptArg $cli "-Root" $wsRoot
        Add-OptArg $cli "-ConvId" $cid

        $res = Invoke-CollabCli @($cli.ToArray())
        $textOut = if ($res.exitCode -ne 0) {
          if ($res.stderr) { $res.stderr } elseif ($res.stdout) { $res.stdout } else { "Command failed with exit code $($res.exitCode)" }
        } else {
          if ($res.stdout) { $res.stdout } else { "OK" }
        }
        Write-Rpc @{
          jsonrpc = "2.0"; id = $id
          result  = @{
            content = @(@{ type = "text"; text = $textOut })
            isError = ($res.exitCode -ne 0)
          }
        }
      }
      default {
        Write-Rpc @{ jsonrpc = "2.0"; id = $id; error = @{ code = -32601; message = "Method not found: $method" } }
      }
    }
  } catch {
    Write-Rpc @{ jsonrpc = "2.0"; id = $id; error = @{ code = -32603; message = $_.Exception.Message } }
  }
}
