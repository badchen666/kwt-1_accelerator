param([string]$Python='python',[switch]$Online,[switch]$Offline)
$ErrorActionPreference='Stop'
$taskEnv=Join-Path $PSScriptRoot '.venv'
if (-not (Test-Path (Join-Path $taskEnv 'Scripts/python.exe'))) {
    & $Python -m venv $taskEnv
    if ($LASTEXITCODE -ne 0) { throw 'Python 3.9 x64 venv creation failed' }
}
$taskPython=Join-Path $taskEnv 'Scripts/python.exe'
& $taskPython -c "import sys; assert sys.version_info[:2]==(3,9) and sys.maxsize>2**32, 'Use Python 3.9 x64 for archived Windows wheels'"
if ($LASTEXITCODE -ne 0) { throw 'Wrong Python version for the archived environment' }
if ($Online -and $Offline) { throw 'Choose either -Online or -Offline' }
if ($Offline -and -not (Test-Path (Join-Path $PSScriptRoot 'wheelhouse'))) { throw 'Place dependency wheels in software/wheelhouse before offline installation' }
if ($Online -or (-not $Offline -and -not (Test-Path (Join-Path $PSScriptRoot 'wheelhouse')))) {
    & $taskPython -B (Join-Path $PSScriptRoot 'install_dependencies.py')
} else {
    & $taskPython -B (Join-Path $PSScriptRoot 'install_dependencies.py') --offline
}
if ($LASTEXITCODE -ne 0) { throw 'Dependency installation failed' }
& $taskPython -m pip check
if ($LASTEXITCODE -ne 0) { throw 'Dependency validation failed' }
