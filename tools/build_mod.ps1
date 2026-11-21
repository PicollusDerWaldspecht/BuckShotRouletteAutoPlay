<#
.SYNOPSIS
  Packs every mod in mods\<Namespace>-<Name>\ into build\<Namespace>-<Name>.zip
  (Mod Loader layout), adds the shared\ code to each zip, and optionally copies
  the zips into the game's mods folder.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\build_mod.ps1 -Install
  powershell -ExecutionPolicy Bypass -File tools\build_mod.ps1 -Mod BuckshotAutoPlay-StateLogger
#>
param(
    [string[]]$Mod,
    [switch]$Install,
    [switch]$Clean,
    [string]$GameDir = "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows"
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$modsSrc = Join-Path $root "mods"
$sharedSrc = Join-Path $root "shared"
$buildDir = Join-Path $root "build"

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

# "-Mod A,B" arrives as one string when called via powershell -File.
if ($Mod) { $Mod = @($Mod | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
$modDirs = Get-ChildItem $modsSrc -Directory | Where-Object { Test-Path (Join-Path $_.FullName "manifest.json") }
if ($Mod) { $modDirs = $modDirs | Where-Object { $Mod -contains $_.Name } }
if (-not $modDirs) { throw "No mods found to build in $modsSrc" }
$bots = @($modDirs | Where-Object { $_.Name -in @("BuckshotAutoPlay-InputTest", "BuckshotAutoPlay-AutoPlay") })
if ($Install -and $bots.Count -gt 1) { throw "Install only one bot mod at a time (InputTest or AutoPlay), use -Mod." }

New-Item -ItemType Directory -Force $buildDir | Out-Null

foreach ($dir in $modDirs) {
    $modId = $dir.Name
    $manifest = Get-Content (Join-Path $dir.FullName "manifest.json") -Raw | ConvertFrom-Json
    $expectedId = "$($manifest.namespace)-$($manifest.name)"
    if ($modId -ne $expectedId) { throw "Folder '$modId' must be named '$expectedId' (namespace-name from manifest.json)" }

    $zipPath = Join-Path $buildDir "$modId.zip"
    if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

    # Build the zip by hand: Compress-Archive in PowerShell 5.1 writes backslashes
    # into entry names, which Godot's resource-pack loader does not understand.
    $zip = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Get-ChildItem $dir.FullName -Recurse -File | ForEach-Object {
            $relative = $_.FullName.Substring($dir.FullName.Length + 1).Replace('\', '/')
            $entryName = "mods-unpacked/$modId/$relative"
            [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $_.FullName, $entryName) | Out-Null
        }
        # Shared code (shared\*) goes into every mod as mods-unpacked/<id>/shared/...
        # so the mods do not depend on each other at runtime.
        if (Test-Path $sharedSrc) {
            Get-ChildItem $sharedSrc -Recurse -File | ForEach-Object {
                $relative = $_.FullName.Substring($sharedSrc.Length + 1).Replace('\', '/')
                $entryName = "mods-unpacked/$modId/shared/$relative"
                [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $_.FullName, $entryName) | Out-Null
            }
        }
    } finally {
        $zip.Dispose()
    }
    Write-Host "Built $zipPath (v$($manifest.version_number))"

    if ($Install) {
        $modsDir = Join-Path $GameDir "mods"
        New-Item -ItemType Directory -Force $modsDir | Out-Null
        Copy-Item $zipPath $modsDir -Force
        Write-Host "  installed to $modsDir"
    }
}

if ($Install -and $Clean) {
    $modsDir = Join-Path $GameDir "mods"
    $keep = @($modDirs | ForEach-Object { "$($_.Name).zip" })
    Get-ChildItem $modsDir -Filter "BuckshotAutoPlay-*.zip" | Where-Object { $keep -notcontains $_.Name } | ForEach-Object {
        Remove-Item $_.FullName -Force
        Write-Host "  removed $($_.Name) from $modsDir"
    }
}
