# Sets up the release PC's two self-hosted runners. See docs/releasing.md.
#
# - "pc-windows", in C:\ghr: the Windows and Android apps.
# - "pc-wsl", in WSL's Ubuntu 24.04, in /srv/ghr (setup-wsl.sh, which this
#   runs): the tests, the server image, the Linux app and the release.
#
# Run it from this folder, in Windows PowerShell, as the user who builds the
# app by hand, with gh signed in as someone who administers the repository:
#
#   powershell -ExecutionPolicy Bypass -File ci\pc-runner\setup-windows.ps1
#
# WSL's sudo asks for its password on the way. Both runners then start in
# the background whenever that user logs on, as scheduled tasks
# (start-at-logon.ps1), so the PC must be on and logged on for a release to
# run: until then its jobs wait, for up to a day. Running it again leaves
# registered runners as they are, and restarts them.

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
        --name pc-windows --labels modulo-pc-windows --no-default-labels `
        --work w
    if ($LASTEXITCODE -ne 0) { throw 'Registering the Windows runner failed.' }
}

# What the logs, which anyone can read once the repository is public, say of
# this PC. In .env, which the runner reads when it starts:
# - HOME, for Git: actions/checkout copies the .gitconfig in HOME into each
#   job, and says where from. Flutter, Rust, Gradle and the Android SDK go by
#   USERPROFILE and APPDATA, not HOME, and still find this user's.
# - _CLUSTER_NETWORK_NAME_, which Windows gives the runner as its computer's
#   name in place of the PC's own, for each job's "Machine name".
$jobHome = Join-Path $Dir 'home'
New-Item -ItemType Directory -Force $jobHome | Out-Null
$envFile = Join-Path $Dir '.env'
$lines = @(if (Test-Path $envFile) { Get-Content $envFile | Where-Object { $_ -notmatch '^(HOME|_CLUSTER_NETWORK_NAME_)=' } })
Set-Content -Encoding ascii $envFile (@($lines) + "HOME=$jobHome" + '_CLUSTER_NETWORK_NAME_=pc-windows')

# --- The WSL runner -----------------------------------------------------------

wsl.exe -d $Distro --cd $PSScriptRoot -- bash ./setup-wsl.sh $repo (Get-RegistrationToken)
if ($LASTEXITCODE -ne 0) { throw 'Setting up the WSL runner failed.' }

# --- Starting them at logon, in the background --------------------------------

& (Join-Path $PSScriptRoot 'start-at-logon.ps1')
