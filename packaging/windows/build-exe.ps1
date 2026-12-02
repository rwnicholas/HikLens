param(
    [switch]$SkipInstall,
    [switch]$OneDir,
    [string]$Python = "python"
)

$ErrorActionPreference = "Stop"

$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$BuildDir = Join-Path $ProjectRoot ".windows-build"
$OutputDir = Join-Path $ProjectRoot "dist"
$SvgIcon = Join-Path $ProjectRoot "packaging\flatpak\io.github.rwnicholas.HikLens.svg"
$IcoPath = Join-Path $BuildDir "HikLens.ico"

New-Item -ItemType Directory -Force -Path $BuildDir, $OutputDir | Out-Null

if (-not $SkipInstall) {
    & $Python -m pip install --disable-pip-version-check --no-cache-dir `
        -r (Join-Path $ProjectRoot "requirements.txt") `
        -r (Join-Path $ProjectRoot "packaging\windows\requirements-build.txt")
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
}

& $Python (Join-Path $PSScriptRoot "make_ico.py") $SvgIcon $IcoPath
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}

$ModeFlag = if ($OneDir) { "--onedir" } else { "--onefile" }
$TargetName = if ($OneDir) { "HikLens" } else { "HikLens-windows-x64" }

& $Python -m PyInstaller `
    --noconfirm `
    --clean `
    $ModeFlag `
    --windowed `
    --name $TargetName `
    --icon $IcoPath `
    --distpath $OutputDir `
    --workpath (Join-Path $BuildDir "build") `
    --specpath $BuildDir `
    (Join-Path $ProjectRoot "cam_viewer.py")

if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}

if ($OneDir) {
    Write-Host "Created $(Join-Path $OutputDir 'HikLens\HikLens.exe')"
} else {
    Write-Host "Created $(Join-Path $OutputDir 'HikLens-windows-x64.exe')"
}
