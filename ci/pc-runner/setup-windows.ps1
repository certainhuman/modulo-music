# Sets up the release PC's two self-hosted runners. See docs/releasing.md.
#
# - "modulo-pc-windows", in C:\ghr: the Windows and Android apps.
# - "modulo-pc-wsl", in WSL's Ubuntu 24.04 (setup-wsl.sh, which this runs):
#   the tests, the server image, the Linux app and the release.
#
# Run it from this folder, in Windows PowerShell, as the user who builds the
# app by hand, with gh signed in as someone who administers the repository:
#
#   powershell -ExecutionPolicy Bypass -File ci\pc-runner\setup-windows.ps1
#
# WSL's sudo asks for its password on the way. Both runners then start
# whenever that user logs on, as scheduled tasks, so the PC must be on and
# logged on for a release to run: until then its jobs wait, for up to a day.
# Running it again leaves registered runners as they are.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$RunnerVersion = '2.338.2'
$RunnerSha256 = 'a1f17aa987fc8158bc7521d284912267a0d01b7c2c4684b33c86783b5e8221cc'
# Short: a Windows build fails once its paths pass 260 characters.
$Dir = 'C:\ghr'
$Distro = 'Ubuntu-24.04'

$repo = gh repo view --json nameWithOwner --jq .nameWithOwner
if ($LASTEXITCODE -ne 0) { throw 'gh could not find the repository: run this from the checkout, with gh signed in.' }

function Get-RegistrationToken {
    $token = gh api -X POST "repos/$repo/actions/runners/registration-token" --jq .token
    if ($LASTEXITCODE -ne 0) { throw 'gh could not get a runner registration token: it needs admin rights on the repository.' }
    return $token
}

# --- The Windows runner -------------------------------------------------------

if (-not (Test-Path (Join-Path $Dir '.runner'))) {
    New-Item -ItemType Directory -Force $Dir | Out-Null
    $zip = Join-Path $Dir 'runner.zip'
    Invoke-WebRequest -UseBasicParsing -OutFile $zip `
        -Uri "https://github.com/actions/runner/releases/download/v$RunnerVersion/actions-runner-win-x64-$RunnerVersion.zip"
    if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $RunnerSha256) {
        Remove-Item $zip
        throw 'The runner download does not have the expected SHA-256.'
    }
    Expand-Archive $zip -DestinationPath $Dir
    Remove-Item $zip
    # Only its own label: nothing but this repository's release jobs reaches it.
    & (Join-Path $Dir 'config.cmd') --unattended --replace `
        --url "https://github.com/$repo" --token (Get-RegistrationToken) `
        --name "$env:COMPUTERNAME-windows" --labels modulo-pc-windows --no-default-labels `
        --work w
    if ($LASTEXITCODE -ne 0) { throw 'Registering the Windows runner failed.' }
}

# --- The WSL runner -----------------------------------------------------------

wsl.exe -d $Distro --cd $PSScriptRoot -- bash ./setup-wsl.sh $repo (Get-RegistrationToken)
if ($LASTEXITCODE -ne 0) { throw 'Setting up the WSL runner failed.' }

# --- Starting them at logon ---------------------------------------------------

# As this user, not as a service: the Windows jobs use this user's Flutter,
# Rust, Android SDK and JAVA_HOME. The WSL runner's wsl.exe also keeps the
# distribution running, which WSL would otherwise shut down when idle.
$user = "$env:USERDOMAIN\$env:USERNAME"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
$tasks = @{
    'Modulo release runner (Windows)' = "& '$Dir\run.cmd'"
    'Modulo release runner (WSL)'     = "wsl.exe -d $Distro --cd ~ -- ./actions-runner/run.sh"
}
foreach ($name in $tasks.Keys) {
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -WindowStyle Hidden -Command `"$($tasks[$name])`""
    Register-ScheduledTask -TaskName $name -Trigger $trigger -Action $action `
        -Settings $settings -User $user -Force | Out-Null
    Start-ScheduledTask -TaskName $name
}

Write-Output 'Both runners are set up and started. Check them under Settings > Actions > Runners.'
