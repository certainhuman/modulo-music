# Makes the release PC's two runners start in the background whenever this
# user logs on, as the scheduled tasks "Modulo release runner (Windows)" and
# "Modulo release runner (WSL)", and (re)starts them now. setup-windows.ps1
# runs it; run it by itself, as the same user, to re-create the tasks or to
# restart the runners:
#
#   powershell -ExecutionPolicy Bypass -File ci\pc-runner\start-at-logon.ps1
#
# It stops runners already running first, so it refuses while one is running
# a job.
#
# As this user, not as a service: the Windows jobs use this user's Flutter,
# Rust, Android SDK and JAVA_HOME. The WSL runner's wsl.exe also keeps the
# distribution running, which WSL would otherwise shut down when idle.
#
# Each runs in a console with no window, "conhost --headless": with Windows
# Terminal as the default terminal, "powershell -WindowStyle Hidden" still
# opens a window, and closing it stops the runner. Their logs are in
# C:\ghr\_diag and, in WSL, /srv/ghr/runner/_diag.

$ErrorActionPreference = 'Stop'

$Dir = 'C:\ghr'
$Distro = 'Ubuntu-24.04'
$WslDir = '/srv/ghr/runner'

# --- Stopping runners already running ----------------------------------------

# Ending a task ends only its console: the runner in it carries on, and a
# second one would then start beside it. So find the runners themselves:
# anything run from $Dir or by run.cmd (the Windows runner, its console and
# its jobs), and the wsl.exe that runs run.sh.
function Get-RunnerProcess {
    Get-CimInstance Win32_Process | Where-Object {
        $_.ExecutablePath -like "$Dir\*" -or
        $_.CommandLine -like "*$Dir\run.cmd*" -or
        $_.CommandLine -like "*$WslDir/run.sh*"
    }
}

$busy = @(Get-RunnerProcess | Where-Object Name -eq 'Runner.Worker.exe').Count -gt 0
wsl.exe -d $Distro -e pgrep -f "^$WslDir/bin/Runner\.Worker" | Out-Null
if ($LASTEXITCODE -eq 0) { $busy = $true }
if ($busy) { throw 'A runner is running a job: run this again once it has finished.' }

# In WSL, the runner gets Ctrl+C, so that it ends its session with GitHub,
# and its scripts then exit by themselves. Killing run.sh first would end the
# WSL session, and the runner with it, before it could. Only this one, by
# its path: other projects' runners may share the distribution.
$listener = "^$WslDir/bin/Runner\.Listener"
$stop = "pkill -INT -f '$listener'; " +
    "for i in `$(seq 40); do pgrep -f '$listener' >/dev/null || break; sleep 0.5; done; " +
    "pkill -KILL -f '$listener'; pkill -KILL -f '[/]srv/ghr/runner/run'; true"
wsl.exe -d $Distro -e bash -c $stop
# On Windows, whole trees: run.cmd restarts a runner that is killed alone.
# Killed, it can't end its session, so the new one waits a few minutes for
# GitHub to drop it. (taskkill complains about trees already gone, which
# 'Stop' would end on.)
foreach ($p in @(Get-RunnerProcess)) {
    & { $ErrorActionPreference = 'Continue'; taskkill.exe /T /F /PID $p.ProcessId 2>&1 | Out-Null }
}
$deadline = (Get-Date).AddSeconds(20)
while (@(Get-RunnerProcess).Count -gt 0) {
    if ((Get-Date) -gt $deadline) { throw 'The runners already running did not stop.' }
    Start-Sleep -Milliseconds 500
}

# --- Starting them at logon, and now -----------------------------------------

$user = "$env:USERDOMAIN\$env:USERNAME"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
# The WSL runner goes when WSL stops (wsl --shutdown, an update), which the
# Windows one would not notice: its run.sh is started again half a minute
# after it ends.
$tasks = [ordered]@{
    'Modulo release runner (Windows)' = "cmd.exe /c `"$Dir\run.cmd`""
    'Modulo release runner (WSL)'     = "cmd.exe /c `"for /l %i in (0,0,1) do @(wsl.exe -d $Distro --cd $WslDir -- $WslDir/run.sh & ping -n 31 127.0.0.1 >nul)`""
}
foreach ($name in $tasks.Keys) {
    $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless $($tasks[$name])"
    Register-ScheduledTask -TaskName $name -Trigger $trigger -Action $action `
        -Settings $settings -User $user -Force | Out-Null
    # Started from here, not by Start-ScheduledTask: Task Scheduler can put
    # a task in an older session of this user that Windows left "Down" after
    # a crash, where no program starts (0xC0000142, seen 2026-12-13), and it
    # says nothing of it.
    Start-Process conhost.exe -ArgumentList "--headless $($tasks[$name])"
}

Write-Output 'Both runners start in the background at logon, and are starting now. Check them under Settings > Actions > Runners.'
