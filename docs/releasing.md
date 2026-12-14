# Releasing Modulo

A release is a GitHub release of the repository with everything built from
one tag:

| File | What |
|---|---|
| `modulo-server-<version>.tar.gz` | The server's Docker image, with the web app, as `docker save` writes it. Load it with `docker load`; see docs/docker.md. |
| `Modulo-<version>-android-arm64.apk` | The Android app, for phones of the last ten years. |
| `Modulo-<version>-android-arm32.apk` | The Android app, for older 32-bit phones. |
| `Modulo-<version>-linux-x64.tar.gz` | The Linux app: run `modulo-<version>/modulo`. It needs GTK 3, libmpv and libsecret installed. Add `--log` to keep a log (see the README's "Logging"). |
| `Modulo-<version>-windows-x64.zip` | The Windows app: unpack it anywhere and run `modulo.exe`. |
| `SHA256SUMS` | The SHA-256 of each. |

The workflow is `.github/workflows/release.yml`. It runs the server's and the
app's tests, then builds the server image and each app in a job of its own,
on two self-hosted runners on the release PC: one in its WSL Ubuntu 24.04,
one on Windows (see "The release PC" below). Nothing is built on the NAS.

## Choosing the version

The server and the apps share one version, `MAJOR.MINOR.PATCH`, and are
released together. Nothing compares versions: the app asks the server what
it can do (`GET /capabilities`), and Android's version code is the release
run's number, so it always goes up whatever the version.

Before 1.0:

- **Minor** (`0.2.0` after `0.1.14`): anything someone would notice: a new
  feature, a change in how something behaves, something new in the API, and
  **every new database migration**. A release that migrates the database
  cannot be undone by going back to the previous image alone: the database
  backed up before it is needed too, so back it up before putting a minor
  release on the NAS (see below).
- **Patch** (`0.2.1` after `0.2.0`): fixes alone, with no migration and
  nothing new. Going back from one is only the image.

A release with both features and fixes is a minor one.

**1.0.0** comes when Modulo is ready for others to run and upgrade without
manual steps. From then on, the major version goes up for a change that an
older app or server cannot work with, or that needs something done by hand
when upgrading; minor and patch mean as above.

Releases up to 0.1.14 were all numbered as patches, whatever they held.
Their tags stay as they are.

## Cutting a release

1. Set the version in the workspace's `Cargo.toml` (`[workspace.package]`).
   The server reports it, and the image is tagged with it. The apps are
   given the same version when they are built, whatever `pubspec.yaml` says.
2. Commit, and push `master`.
3. Tag the commit and push the tag:

   ```bash
   git tag v0.2.0
   git push origin v0.2.0
   ```

The release PC must be on, with its user logged on: until it is, the run's
jobs wait, for up to a day. The workflow refuses a tag that does not match
`Cargo.toml`. The release notes are GitHub's own, made from the commits and
pull requests since the last release.

A **dry run** builds everything without releasing anything: on GitHub, open
Actions → Release → Run workflow, and choose a branch. The builds can then be
downloaded from the run's page for a day. Run on a tag, it can publish too.

**What it costs.** Jobs on self-hosted runners don't draw on the $12 of
GitHub-hosted compute that GitHub Free gives a private repository each
month; [GitHub's billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)
says whether it charges anything for self-hosted minutes. The builds are
kept for a day, against the 500 MB of artifact storage that comes with the
plan, which counts by the hour.

**When the app moves to another Flutter,** change `FLUTTER_VERSION` in the
workflow and in the `Dockerfile`, which builds the web app, and move the
release PC's own Flutter to it too: the Windows and Android jobs build with
that one, and stop if its version differs.

### Putting a new server on the NAS

Download `modulo-server-<version>.tar.gz` from the release. Then load it and
point the app at it, as in docs/docker.md:

```bash
sudo docker load -i modulo-server-<version>.tar.gz
```

Then change `image:` in the app's YAML to `modulo-server:<version>` and save
the app, or `midclt call -j app.update`. Restarting the container alone
keeps the old image.

## Signing the Android app

Android installs an update over an older copy only if both were signed with
the same key. The release workflow signs with your key when the repository
has these secrets. Without them it signs with a throwaway debug key, and
warns.

| Secret | |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | The keystore file, in base64. |
| `ANDROID_KEYSTORE_PASSWORD` | The keystore's password. |
| `ANDROID_KEY_ALIAS` | The key's alias in it. |
| `ANDROID_KEY_PASSWORD` | The key's password. |

To make a key once, on a computer of your own, with the JDK's `keytool`:

```bash
keytool -genkeypair -v -keystore modulo-release.jks -alias modulo -keyalg RSA -keysize 4096 -validity 10000
```

Then add it to the repository, typing the passwords when `gh` asks for them:

```bash
gh secret set ANDROID_KEYSTORE_BASE64 < <(base64 -w0 modulo-release.jks)
gh secret set ANDROID_KEY_ALIAS --body modulo
gh secret set ANDROID_KEYSTORE_PASSWORD
gh secret set ANDROID_KEY_PASSWORD
```

Keep `modulo-release.jks` and its passwords safe, outside the repository:
there is no other way to sign an update that installs over the apps already
out there. The passwords should have no backslashes in them, since they end
up in a `.properties` file.

To sign a local release build with the same key, write `app/android/key.properties`.
Git ignores it, along with `*.jks`:

```properties
storeFile=/path/to/modulo-release.jks
storePassword=...
keyAlias=modulo
keyPassword=...
```

## The release PC

Two runners on one Windows PC build releases, both set up by
`ci/pc-runner/setup-windows.ps1`:

| Runner | Where | Jobs |
|---|---|---|
| `modulo-pc-wsl` | WSL's `Ubuntu-24.04`, in `~/actions-runner` | the tests, the server image, the Linux app, the release |
| `modulo-pc-windows` | Windows, in `C:\ghr` | the Windows app, the Android app |

Each has only its own label, not GitHub's default `self-hosted`, `Linux` and
the like, so no other workflow, and none of the old tags' (which ask for the
NAS's `modulo-linux`), can reach them.

**Before setting it up**, the PC needs:

- in WSL, Docker Engine, usable without sudo (in the `docker` group). The
  script installs the rest there with sudo: the Linux app's build tools and
  libraries, ffmpeg for the server's tests, gh for the release, and rustup;
- on Windows, what building the app by hand needs: Flutter at
  `FLUTTER_VERSION` on the `PATH`, Visual Studio's C++ tools, the Android
  SDK with its licenses accepted, `JAVA_HOME` pointing at a JDK 21, rustup,
  and Git;
- gh, signed in as someone who administers the repository, to register the
  runners.

Then, from the checkout, in Windows PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File ci\pc-runner\setup-windows.ps1
```

It registers both runners and makes two scheduled tasks, "Modulo release
runner (Windows)" and "(WSL)", that start them in the background whenever
that user logs on. They run as that user, not as services, since the
Windows jobs use that user's Flutter, Rust, Android SDK and `JAVA_HOME`; and
the WSL runner's `wsl.exe` keeps the distribution running, which WSL would
otherwise shut down when idle; if WSL is stopped all the same, by
`wsl --shutdown` or an update, its task starts the runner again half a
minute later. The Windows jobs build with the PC's own
`stable` Rust (keep it current with `rustup update`); the WSL jobs install
the latest stable each run.

The runners have no window: each runs in `conhost --headless`, since with
Windows Terminal as the default terminal `powershell -WindowStyle Hidden`
still opens one, and closing it stops the runner. Their logs are in
`C:\ghr\_diag` and, in WSL, `~/actions-runner/_diag`. To restart them, or
re-create the tasks, run this; it refuses while a job is running, and ending
a task in Task Scheduler leaves its runner running:

```powershell
powershell -ExecutionPolicy Bypass -File ci\pc-runner\start-at-logon.ps1
```

The WSL runner is back at once. The Windows one is killed, so it can't end
its session with GitHub, and its successor takes a few minutes to pick up
jobs, until GitHub drops the old session.

**What stays on the PC between releases:** Docker's build cache, so that
the image usually rebuilds only the workspace's own code; the server tests'
build, in `~/.cache/modulo-release`; Flutter, in the WSL runner's tool cache;
and Cargo's, pub's and Gradle's downloads. The checkout itself is cleaned
for every job, so the apps' own Rust is built afresh each time. To reclaim
the space, delete `~/.cache/modulo-release` or run `docker builder prune` in
WSL; the next release is then slower.

**Security.** The runners run whatever the workflow of the pushed tag says,
as the PC's user, and the Android job is given the signing key. Only people
with write access can push a tag or start a run. Never give the workflow a
`pull_request` trigger, which would run other people's code on the PC.

**To retire a runner,** remove it under Settings → Actions → Runners, delete
its scheduled task, end its `Runner.Listener` process, and delete its folder.

## Never build on the NAS

Up to v0.1.5 the tests, the server image and the Android and Linux apps were
built by a self-hosted runner on the NAS, from `ci/runner/`. Its services
share one SSD. Each kind of build stalled it enough that other apps' workers
lost their leases and restarted, and so did the tests built from scratch
with the lighter settings tried later (no debug info, four links at a time).
So never register a runner on the NAS again. Loading a finished image there
is fine.

The NAS's runner was unregistered on 2026-11-22. Its app (`modulo-runner` on
TrueNAS) and that app's volumes can go too. A run uses the workflow of the
tag it runs on, so re-running v0.1.5 or older now waits for a runner that
never comes: don't. (v0.1.5 has no release: its run was canceled.)
