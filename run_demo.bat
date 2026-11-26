@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0"
if errorlevel 1 (
    echo Could not open the application folder.
    pause
    exit /b 1
)

if not exist "app.py" (
    echo app.py is missing. Put this launcher in the same folder as app.py.
    goto failed
)

set "VENV_PY=.venv\Scripts\python.exe"
set "HF_HUB_DISABLE_TELEMETRY=1"
set "DO_NOT_TRACK=1"

call :check_runtime
if not errorlevel 1 goto launch

echo Preparing the application. The first run may take a few minutes.
set "DEMO_LAUNCHER=%CD%\%~nx0"
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; try { $file=$env:DEMO_LAUNCHER; $lines=[IO.File]::ReadAllLines($file); $start=[Array]::IndexOf($lines,':embedded_setup'); if ($start -lt 0) { throw 'Setup section missing.' }; $body=$lines[($start+1)..($lines.Length-1)] -join [Environment]::NewLine; Set-Location -LiteralPath (Split-Path -Parent $file); & ([scriptblock]::Create($body)); exit 0 } catch { [Console]::Error.WriteLine(($_ | Out-String)); exit 1 }"
if errorlevel 1 (
    echo Setup failed. See the PowerShell output above.
    goto failed
)

call :check_runtime
if errorlevel 1 (
    echo Setup finished, but the app is not ready. Check the environment, Streamlit, and model download.
    goto failed
)

:launch
set "HF_HUB_OFFLINE=1"
echo Starting the local app...
"%VENV_PY%" -m streamlit run "app.py" --server.address 127.0.0.1 --server.headless false
if errorlevel 1 (
    echo Streamlit exited with an error. See the output above.
    goto failed
)
popd
exit /b 0

:check_runtime
if not exist ".venv\.app-ready-v2" exit /b 1
if not exist "%VENV_PY%" exit /b 1
"%VENV_PY%" -c "from importlib.util import find_spec; from core import ROOT, read_config, validate_model; assert find_spec('streamlit') is not None; cfg=read_config(); [validate_model(ROOT / cfg[key]) for key in ('asr_model', 'llm_model')]" >nul 2>&1
exit /b %ERRORLEVEL%

:failed
popd
pause
exit /b 1

:embedded_setup
$ErrorActionPreference = 'Stop'
$projectRoot = (Get-Location).Path

$env:HF_HUB_DISABLE_TELEMETRY = '1'
$env:DO_NOT_TRACK = '1'
Remove-Item Env:HF_HUB_OFFLINE -ErrorAction SilentlyContinue

$pythonProbe = "import struct, platform, sys; sys.exit(1) if sys.version_info[:2] != (3, 11) or struct.calcsize('P') != 8 or platform.machine().upper() not in ('AMD64', 'X86_64') else print(sys.executable)"
$venvPython = Join-Path $projectRoot '.venv\Scripts\python.exe'
$readyFile = Join-Path $projectRoot '.venv\.app-ready-v2'

function Get-CompatiblePython {
    param([string]$Command, [string[]]$Arguments = @())

    # A missing or wrong Python is an expected outcome during detection.
    $ErrorActionPreference = 'Continue'
    $result = & $Command @Arguments -c $pythonProbe 2>$null
    if ($LASTEXITCODE -eq 0 -and $result -and (Test-Path -LiteralPath $result -PathType Leaf)) {
        return $result
    }
}

function Find-Python311 {
    $launcher = Get-Command py.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($launcher) {
        $found = Get-CompatiblePython -Command $launcher.Source -Arguments @('-3.11-64')
        if ($found) { return $found }
    }

    $paths = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python311\python.exe')
        (Join-Path $env:ProgramFiles 'Python311\python.exe')
    )
    $onPath = Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($onPath -and $onPath.Source -notlike '*\Microsoft\WindowsApps\python.exe') {
        $paths += $onPath.Source
    }
    foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $found = Get-CompatiblePython -Command $path
            if ($found) { return $found }
        }
    }
}

function Install-Python311 {
    $manager = Get-Command pymanager.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($manager) {
        Write-Host 'Installing Python 3.11 x64 with Python Install Manager...'
        & $manager.Source install 3.11-64 | Out-Host
        if ($LASTEXITCODE -eq 0) {
            $found = Get-CompatiblePython -Command $manager.Source -Arguments @('exec', '-V:3.11-64')
            if ($found) { return $found }
        }
    }

    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($winget) {
        Write-Host 'Installing Python 3.11 x64 for this user with WinGet...'
        & $winget.Source install --id Python.Python.3.11 --exact --source winget --architecture x64 --scope user --silent --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Host
        $found = Find-Python311
        if ($found) { return $found }
    }

    throw 'Automatic installation could not provide Python 3.11 x64. Install it from python.org, then double-click run_demo.bat again.'
}

foreach ($name in @('requirements.txt', 'download_models.py')) {
    if (-not (Test-Path -LiteralPath $name -PathType Leaf)) {
        throw "Missing project file: $name. Extract the full demo ZIP and run the launcher again."
    }
}

if (Test-Path -LiteralPath $readyFile) {
    Remove-Item -LiteralPath $readyFile
}

if (Test-Path -LiteralPath $venvPython -PathType Leaf) {
    if (-not (Get-CompatiblePython -Command $venvPython)) {
        throw 'The existing .venv is broken or uses a different Python. Rename .venv to .venv-old, then run the launcher again.'
    }
} else {
    $python = Find-Python311
    if (-not $python) { $python = Install-Python311 }
    Write-Host 'Creating the application environment...'
    & $python -m venv .venv
    if ($LASTEXITCODE -ne 0) { throw 'Creating the Python environment failed.' }
}

& $venvPython -m pip install --upgrade pip
if ($LASTEXITCODE -ne 0) { throw 'pip upgrade failed.' }
& $venvPython -m pip install -r requirements.txt
if ($LASTEXITCODE -ne 0) { throw 'Dependency installation failed.' }
& $venvPython -m pip check
if ($LASTEXITCODE -ne 0) { throw 'Dependency compatibility check failed.' }
Write-Host 'Downloading application models...'
& $venvPython download_models.py
if ($LASTEXITCODE -ne 0) { throw 'Model download failed. Check the output above, then run the launcher again.' }

Set-Content -LiteralPath $readyFile -Value 'Setup completed.'
Write-Host 'Application setup is complete.'
