<#
.SYNOPSIS
  Offline comparison of bot policies (simple rules vs Expectimax planner)
  over whole batches of the normal game, played against the dealer model.
  Runs tests\simulate.gd headless with the game exe.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Attempts 300 -Seed 7
#>
param(
    [int]$Attempts = 200,
    [int]$Seed = 1,
    [string]$GameDir = "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows"
)

$root = Split-Path -Parent $PSScriptRoot
$script = (Join-Path $root "tests\simulate.gd").Replace('\', '/')
$exe = Join-Path $GameDir "Buckshot Roulette.exe"
if (-not (Test-Path $exe)) { throw "Game exe not found: $exe" }

$repoPath = $root.Replace('\', '/')
& $exe --headless --script $script -- $Attempts $Seed 2>&1 | ForEach-Object { "$_" } | Where-Object {
    $_ -match '^(==|  )' -or $_ -match 'SCRIPT ERROR|Parse Error' -or $_.Contains($repoPath)
}
exit $LASTEXITCODE
