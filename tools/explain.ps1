<#
.SYNOPSIS
  Explains the AutoPlay bot's decisions: runs tools\explain\explain.gd headless
  with the game exe (no Godot editor needed) and writes one HTML page per log
  (open it with a double click), or follows a running game live.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -All
  powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -Log testdata\playtests\2026-11-24_autoplay-v0.6.7_normal_x4_actions.jsonl
  powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -Live

  Several logs: -Log a.jsonl,b.jsonl (paths must not contain commas).
#>
param(
    [string[]]$Log = @(),
    [switch]$All,
    [switch]$Live,
    [string]$Out = "",
    [string]$GameDir = "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows"
)

$root = Split-Path -Parent $PSScriptRoot
if ($Out -eq "") { $Out = Join-Path $root "build\explain" }
$script = (Join-Path $root "tools\explain\explain.gd").Replace('\', '/')
$exe = Join-Path $GameDir "Buckshot Roulette.exe"
if (-not (Test-Path $exe)) { throw "Game exe not found: $exe" }
New-Item -ItemType Directory -Force $Out | Out-Null
$outDir = (Resolve-Path $Out).Path.Replace('\', '/')

if ($Live) {
    $exeArgs = @("live", $outDir)
} else {
    $files = @()
    if ($All) {
        $files += Get-ChildItem (Join-Path $root "testdata\playtests") -Filter "*autoplay*actions*.jsonl" | ForEach-Object { $_.FullName }
    }
    # With "powershell -File", "-Log a,b" arrives as one string: split it here.
    foreach ($l in ($Log | ForEach-Object { $_ -split ',' } | Where-Object { $_ -ne '' })) {
        $files += (Resolve-Path $l -ErrorAction Stop).Path
    }
    if ($files.Count -eq 0) { throw "Nothing to explain: give -Log <file>, -All or -Live" }
    $exeArgs = @("file", $outDir) + ($files | ForEach-Object { $_.Replace('\', '/') })
}

# The game prints its own start-up lines (ModLoader, Steam); keep only the explainer's.
& $exe --headless --script $script -- @exeArgs 2>&1 | ForEach-Object { "$_" } | Where-Object {
    $_ -match 'EXPLAIN|LIVE|SCRIPT ERROR|Parse Error'
}
exit $LASTEXITCODE
