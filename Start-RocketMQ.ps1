$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts/windows-common.ps1')

$mutex = Enter-RocketMqControlLock $PSScriptRoot
try {
    $deployment = Get-RocketMqDeployment $PSScriptRoot
    [void][IO.Directory]::CreateDirectory($deployment.Runtime)
    [IO.File]::WriteAllText((Join-Path $deployment.Runtime '.gitignore'), "*`n", [Text.UTF8Encoding]::new($false))
    $status = Get-RocketMqKeeper $deployment
    $keeperRunning = $status.state -eq 'running'
    if (-not $keeperRunning -or -not (Test-RocketMqWindowsKeeper $deployment $status)) {
        $token = if ($keeperRunning) { $status.token } else { [Guid]::NewGuid().ToString('N') }
        $process = Start-RocketMqHiddenKeeper $deployment $token $keeperRunning
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 250
            $status = Get-RocketMqKeeper $deployment
            $process.Refresh()
            if ($process.HasExited) {
                throw ('The WSL keeper exited. Inspect ' + (Join-Path $deployment.Runtime 'keeper-error.log'))
            }
        } until (($status.state -eq 'running' -and $status.token -eq $token) -or [DateTime]::UtcNow -ge $deadline)
        if ($status.state -ne 'running' -or $status.token -ne $token) {
            throw 'The project WSL keeper did not become ready within 30 seconds.'
        }
        Save-RocketMqWindowsKeeper $deployment $process $status
    }
    Write-Host ('WSL keeper Linux PID ' + $status.pid)
    Invoke-RocketMqControl $deployment 'up'
} finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
