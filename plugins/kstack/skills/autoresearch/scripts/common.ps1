# Shared helpers for the PowerShell scripts. Works on Windows PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference = 'Continue'; $utf8 = New-Object Text.UTF8Encoding $false
try { [Console]::OutputEncoding = $utf8; [Console]::InputEncoding = $utf8 } catch {}
$OutputEncoding = $utf8; [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture
$Win = ($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows
$ArHome = if ($env:AR_HOME) { $env:AR_HOME } else { "$HOME/.kstack/autoresearch" }; $ArHome = $ArHome -replace '\\', '/'
function Read-Text($p) { [IO.File]::ReadAllText($p, $utf8) }
function Write-Text($p, $t) { [IO.File]::WriteAllText($p, $t, $utf8) }
function Add-Text($p, $t) { [IO.File]::AppendAllText($p, $t, $utf8) }
function Read-Rows($p) { if (Test-Path $p) { @((Read-Text $p) -split "`n" | Where-Object { $_ -ne '' }) } else { @() } }
function Read-StdIn { (New-Object IO.StreamReader ([Console]::OpenStandardInput()), $utf8).ReadToEnd() }
function Format-Path($p) { $v = ("$p" -replace '^~(?=$|[/\\])', $HOME.Replace('$', '$$') -replace '\\', '/').ToLowerInvariant() -replace '/{2,}', '/' -replace '/(\./)+', '/'; if ($Win -and $v -match '^/([a-z])(/.*)?$') { $v = $Matches[1] + ':' + $Matches[2] }; $v }
function Read-Hook { # session, tool, path, text, cwd
  $raw = Read-StdIn; try { $j = $raw | ConvertFrom-Json -ErrorAction Stop } catch { $j = $null }
  if (-not $j) { $id = if ($raw -match '"session_id"\s*:\s*"([^"\\]+)"') { $Matches[1] } else { '' }; return @{ sid = $id; tool = ''; path = ''; text = ''; cwd = '' } }
  $i = $j.tool_input; $path = if ($i.file_path) { $i.file_path } elseif ($i.notebook_path) { $i.notebook_path } else { $i.path }; $text = if ($i.command) { $i.command -replace '\\\r?\n', ' ' -replace '\r?\n', ' ; ' } elseif ($i.prompt) { $i.prompt } else { $j.prompt }
  @{ agent = "$($j.agent_id)"; sid = "$($j.session_id)"; tool = "$($j.tool_name)"; path = "$path"; text = ("$text" -replace '[\r\n\t]', ' '); cwd = "$($j.cwd)" }
}
