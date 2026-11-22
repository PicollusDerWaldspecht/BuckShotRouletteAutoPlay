<#
.SYNOPSIS
  Offline evaluation of bot policies over whole batches of the normal game,
  played against the dealer model. Runs tests\simulate.gd headless with the
  game exe.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Attempts 500 -Seed 7
  powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Mode tune -Attempts 200 -Seed 3 -Sweeps 1
  powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Mode check -Attempts 300 -Seed 21 -Overrides '{"weights.next_handout":1.0}'
  powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Mode deaths -Attempts 400 -Seed 17
#>
param(
    [ValidateSet("compare", "tune", "check", "don", "deaths")]
    [string]$Mode = "compare",
    [int]$Attempts = 200,
    [int]$Seed = 1,
    [int]$Sweeps = 1,
    [string]$Overrides = "{}",
    [string]$GameDir = "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows"
)

$root = Split-Path -Parent $PSScriptRoot
$script = (Join-Path $root "tests\simulate.gd").Replace('\', '/')
$exe = Join-Path $GameDir "Buckshot Roulette.exe"
if (-not (Test-Path $exe)) { throw "Game exe not found: $exe" }

$repoPath = $root.Replace('\', '/')
$extra = if ($Mode -in @("check", "don", "deaths")) { $Overrides } else { "$Sweeps" }
& $exe --headless --script $script -- $Mode $Attempts $Seed $extra 2>&1 | ForEach-Object { "$_" } | Where-Object {
    $_ -match '^(==|  |--)' -or $_ -match 'SCRIPT ERROR|Parse Error' -or $_.Contains($repoPath)
}
exit $LASTEXITCODE
