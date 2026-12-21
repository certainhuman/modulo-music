# Release runners

Use a dedicated build PC. Both self-hosted runners execute workflow
code as the signed-in user. The Android job can access the signing key.
Restrict tag pushes and manual runs to trusted maintainers. Keep
untrusted pull request code off these runners.

| Custom label | Location | Jobs |
|---|---|---|
| `modulo-pc-wsl` | Ubuntu 24.04 under WSL, `/srv/ghr/runner` | Tests, x86-64 server image, Linux app, release and GHCR publication |
| `modulo-pc-windows` | Windows, `C:\ghr` | Windows and Android apps |

Jobs on the release PC must request the runner's custom label. Labels select
runners and provide no authorization boundary.

## Setup

1. In WSL install Docker Engine and the Buildx plugin. Verify that the
   build user can run `docker info` and `docker buildx version` without sudo.
   Setup uses sudo for Linux build dependencies, ffmpeg, GitHub CLI and rustup.
2. On Windows install the workflow's Flutter version on `PATH`, Visual
   Studio C++ tools, Android SDK with licenses accepted, JDK 21 with
   `JAVA_HOME` set, rustup and Git. Keep stable Rust current with
   `rustup update`. WSL jobs install stable Rust each run. On both, app
   builds have rustup fetch the version in `app/rust/rust-toolchain.toml`.
3. Sign into GitHub CLI with repository administration access. Review
   [the setup script](../ci/pc-runner/setup-windows.ps1), then run it
   from the checkout in Windows PowerShell.

```powershell
powershell -ExecutionPolicy Bypass -File ci\pc-runner\setup-windows.ps1
```

Setup registers both runners and creates scheduled tasks **Modulo release
runner (Windows)** and **Modulo release runner (WSL)**. Both start at
logon. Keep the PC on and the user logged in during releases. Check that
both runners show as idle under **Settings → Actions → Runners** before a
[dry run](releasing.md#cutting-a-release).

## Log privacy

Release logs are public. Use generic runner and machine names `pc-wsl`
and `pc-windows`. WSL uses `/srv/ghr/home` and sets the hostname in
`/etc/wsl.conf`. The Windows runner sets `_CLUSTER_NETWORK_NAME_` in
its `.env` and uses `C:\ghr\home` for Git. Check logs for personal paths
and machine details when changing tools.

## Recovery and maintenance

- Inspect `C:\ghr\_diag` or `/srv/ghr/runner/_diag`. The headless WSL
  task retries after about 30 seconds if WSL shuts down.
- To restart idle runners or recreate tasks, use the command below.
  The script refuses during a job. Ending a scheduled task alone can
  leave the listener running. After a restart, GitHub may take a few
  minutes to release the previous Windows session.
- Jobs clean the checkout. Docker layers, `/srv/ghr/home/.cache/modulo-release`,
  the WSL Flutter tool cache and Cargo, pub and Gradle downloads persist.
  Check disk usage and clean only the intended cache while idle.

```powershell
powershell -ExecutionPolicy Bypass -File ci\pc-runner\start-at-logon.ps1
```

## Retirement

Wait for jobs to finish. Remove the runner under **Settings → Actions →
Runners**, delete its scheduled task, end its `Runner.Listener` process
and verify its installation path before removing that runner's folder.
