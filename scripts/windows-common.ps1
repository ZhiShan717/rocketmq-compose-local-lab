Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

function Get-RocketMqDeployment([string]$ProjectRoot) {
    $linuxPath = & wsl.exe -d Ubuntu -u root --exec /usr/bin/wslpath -a -u $ProjectRoot
    if ($LASTEXITCODE -ne 0) { throw 'Could not convert the project path with wslpath.' }
    $linuxPath = ($linuxPath -join "`n").Trim()
    return [pscustomobject]@{
        ProjectRoot = $ProjectRoot
        LinuxRoot = $linuxPath
        Runtime = Join-Path $ProjectRoot '.runtime'
        Control = $linuxPath + '/scripts/control.py'
        Keeper = $linuxPath + '/scripts/wsl_keeper.py'
        WindowsState = Join-Path $ProjectRoot '.runtime/windows-helper.json'
    }
}

function Invoke-RocketMqControl($Deployment, [string]$Action) {
    & wsl.exe -d Ubuntu -u root --exec /usr/bin/python3 $Deployment.Control $Action
    if ($LASTEXITCODE -ne 0) { throw ('RocketMQ control action failed. ' + $Action) }
}

function Get-RocketMqKeeper($Deployment) {
    $json = Invoke-RocketMqControl $Deployment 'keeper-status'
    return (($json -join "`n") | ConvertFrom-Json)
}

function Enter-RocketMqControlLock([string]$ProjectRoot) {
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $algorithm.ComputeHash([Text.Encoding]::UTF8.GetBytes($ProjectRoot.ToLowerInvariant()))
        $identity = ([BitConverter]::ToString($hash)).Replace('-', '').Substring(0, 20)
    } finally {
        $algorithm.Dispose()
    }
    $mutex = [Threading.Mutex]::new($false, 'Local\RocketMqDeployment-' + $identity)
    try {
        $acquired = $mutex.WaitOne(60000)
    } catch [Threading.AbandonedMutexException] {
        $acquired = $true
    }
    if (-not $acquired) {
        $mutex.Dispose()
        throw 'Another start or stop operation is still running for this project.'
    }
    return $mutex
}

function Test-RocketMqWindowsKeeper($Deployment, $Status) {
    if (-not (Test-Path -LiteralPath $Deployment.WindowsState -PathType Leaf)) { return $false }
    $state = Get-Content -Raw -Encoding UTF8 -LiteralPath $Deployment.WindowsState | ConvertFrom-Json
    if ($state.Token -ne $Status.token -or $state.LinuxPid -ne $Status.pid) { return $false }
    $process = Get-Process -Id $state.WindowsPid -ErrorAction SilentlyContinue
    if ($null -eq $process) { return $false }
    $recordedStart = ([DateTime]$state.StartedUtc).ToUniversalTime()
    if ($process.StartTime.ToUniversalTime().Ticks -ne $recordedStart.Ticks) { return $false }
    $details = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $state.WindowsPid)
    if ($null -eq $details) { return $false }
    return $details.Name -eq 'wsl.exe' -and
        ([string]$details.CommandLine).Contains($Deployment.Keeper) -and
        ([string]$details.CommandLine).Contains($Status.token)
}

function Start-RocketMqHiddenKeeper($Deployment, [string]$Token, [bool]$Attach) {
    $arguments = @('-d', 'Ubuntu', '-u', 'root', '--exec', '/usr/bin/python3', $Deployment.Keeper, '--token', $Token)
    if ($Attach) { $arguments += '--attach' }
    # WSL parses its option names from the native command line. Preserve those
    # options and quote paths only when whitespace requires it.
    $nativeArguments = @($arguments | ForEach-Object {
        if ($_ -match '\s') { '"' + $_.Replace('"', '\"') + '"' } else { $_ }
    })
    return Start-Process -FilePath (Get-Command wsl.exe).Source -ArgumentList $nativeArguments -WindowStyle Hidden -WorkingDirectory $Deployment.ProjectRoot -RedirectStandardOutput (Join-Path $Deployment.Runtime 'keeper-output.log') -RedirectStandardError (Join-Path $Deployment.Runtime 'keeper-error.log') -PassThru
}

function Save-RocketMqWindowsKeeper($Deployment, $Process, $Status) {
    $state = [ordered]@{
        WindowsPid = $Process.Id
        StartedUtc = $Process.StartTime.ToUniversalTime().ToString('o')
        LinuxPid = $Status.pid
        ScriptPath = $Deployment.Keeper
        Token = $Status.token
    }
    $temporary = $Deployment.WindowsState + '.tmp'
    [IO.File]::WriteAllText($temporary, ($state | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporary -Destination $Deployment.WindowsState -Force
    [IO.File]::WriteAllText((Join-Path $Deployment.Runtime 'windows-helper.pid'), [string]$Process.Id, [Text.UTF8Encoding]::new($false))
}
