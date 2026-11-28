$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts/windows-common.ps1')

$mutex = Enter-RocketMqControlLock $PSScriptRoot
try {
    $deployment = Get-RocketMqDeployment $PSScriptRoot
    Invoke-RocketMqControl $deployment 'stop'
    if (Test-Path -LiteralPath $deployment.WindowsState -PathType Leaf) {
        $state = Get-Content -Raw -Encoding UTF8 -LiteralPath $deployment.WindowsState | ConvertFrom-Json
        $process = Get-Process -Id $state.WindowsPid -ErrorAction SilentlyContinue
        $recordedStart = ([DateTime]$state.StartedUtc).ToUniversalTime()
        if ($null -ne $process -and $process.StartTime.ToUniversalTime().Ticks -eq $recordedStart.Ticks) {
            $details = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $state.WindowsPid)
            if ($null -ne $details -and $details.Name -eq 'wsl.exe' -and
                ([string]$details.CommandLine).Contains($deployment.Keeper) -and
                ([string]$details.CommandLine).Contains($state.Token)) {
                if (-not $process.WaitForExit(10000)) {
                    Write-Warning 'The verified Windows WSL wrapper is still exiting. No process was forcibly terminated.'
                }
            }
        }
    }
    Write-Host 'RocketMQ services and the project WSL keeper are stopped. Containers and business volumes are retained.'
} finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
