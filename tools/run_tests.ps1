<#
.SYNOPSIS
  Runs tests\run_tests.gd headless with the game exe (no Godot editor needed).
  Exit code 0 = all tests passed.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\run_tests.ps1
#>
param(
    [string]$GameDir = "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows"
)

$root = Split-Path -Parent $PSScriptRoot
$script = (Join-Path $root "tests\run_tests.gd").Replace('\', '/')
$exe = Join-Path $GameDir "Buckshot Roulette.exe"
if (-not (Test-Path $exe)) { throw "Game exe not found: $exe" }

# The game prints its own start-up lines (ModLoader, Steam); keep only test output.
$output = & $exe --headless --script $script 2>&1 | ForEach-Object { "$_" }
$code = $LASTEXITCODE
$repoPath = $root.Replace('\', '/')
$output | Where-Object {
    $_ -match '^(==|  FAIL|  \S)' -or $_ -match 'SCRIPT ERROR|Parse Error' -or $_.Contains($repoPath)
}
exit $code
