param([ValidateSet('all','smoke','evaluate','calibrate')][string]$Stage='smoke')
$ErrorActionPreference='Stop'
$taskRoot=Split-Path -Parent $PSScriptRoot
$env:PYTHONPATH=$PSScriptRoot
$env:PYTHONDONTWRITEBYTECODE='1'
$env:OPENBLAS_NUM_THREADS='1'
$env:OMP_NUM_THREADS='4'
$python=Join-Path $PSScriptRoot '.venv/Scripts/python.exe'
Push-Location $taskRoot
try {
    if ($Stage -ne 'smoke') {
        & $python -B -u -m kwt.prepare full
        if ($LASTEXITCODE -ne 0) { throw 'Frozen evaluation data preparation failed' }
    }
    & $python -B -u -m kwt.selftest
    if ($LASTEXITCODE -ne 0) { throw 'Comparator/observer selftests failed' }
    & $python -B -u -m kwt.run $Stage
    if ($LASTEXITCODE -ne 0) { throw 'Reference acceptance failed' }
    if ($Stage -eq 'all') {
        & $python -B -u -m kwt.acceptance
        if ($LASTEXITCODE -ne 0) { throw 'Release acceptance failed' }
    }
} finally { Pop-Location }
