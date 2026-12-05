@echo off
setlocal
set "DRAFTTOOL_ROOT=%~dp0"
set "DRAFTTOOL_PLUGINS=%APPDATA%\SketchUp\SketchUp 2026\SketchUp\Plugins"
where git >nul 2>nul || (echo Git is required. Install Git for Windows first. & exit /b 1)
powershell -NoProfile -Command "$ErrorActionPreference='Stop'; $p=$env:DRAFTTOOL_PLUGINS; $r=[IO.Path]::GetFullPath($env:DRAFTTOOL_ROOT); New-Item -ItemType Directory -Force -Path $p | Out-Null; Copy-Item -LiteralPath (Join-Path $r 'dev/drafttool_dev.rb') -Destination (Join-Path $p 'drafttool_dev.rb') -Force; [IO.File]::WriteAllText((Join-Path $p 'drafttool_dev_path.txt'),$r,(New-Object System.Text.UTF8Encoding($false))); Write-Host 'DraftTool DEV loader installed.'"
if errorlevel 1 exit /b 1
echo Open SketchUp or load the loader once using Ruby Console as described in README.
