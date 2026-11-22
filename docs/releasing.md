# Releasing Modulo

A release is a GitHub release of the repository with everything built from
one tag:

| File | What |
|---|---|
| `modulo-server-<version>.tar.gz` | The server's Docker image, with the web app, as `docker save` writes it. Load it with `docker load`; see docs/docker.md. |
| `Modulo-<version>-android-arm64.apk` | The Android app, for phones of the last ten years. |
| `Modulo-<version>-android-arm32.apk` | The Android app, for older 32-bit phones. |
| `Modulo-<version>-linux-x64.tar.gz` | The Linux app: run `modulo-<version>/modulo`. It needs GTK 3, libmpv and libsecret installed. |
| `Modulo-<version>-windows-x64.zip` | The Windows app: unpack it anywhere and run `modulo.exe`. |
| `SHA256SUMS` | The SHA-256 of each. |

The workflow is `.github/workflows/release.yml`. It runs the server's and the
app's tests, then builds everything:

- the server image, and the Android and Linux apps, on a self-hosted runner,
  described below;
- the Windows app on one of GitHub's Windows runners.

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

The workflow refuses a tag that does not match `Cargo.toml`. The release
notes are GitHub's own, made from the commits and pull requests since the
last release.

A **dry run** builds everything without releasing anything: on GitHub, open
Actions → Release → Run workflow, and choose a branch. The builds can then be
downloaded from the run's page for a day. Run on a tag, it can publish too.

**GitHub's minutes.** The repository is private, so jobs on GitHub's runners
count against the account's free minutes, and Windows minutes count twice.
Only the Windows app is built there, about 15 minutes, so a release costs
about 30 minutes of the 2,000 a month. Jobs on the self-hosted runner cost
nothing.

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

## The self-hosted runner

The runner runs on a Linux machine of yours (x86_64, Docker). The project's
runs on the NAS beside the server. It is two containers, in
`ci/runner/compose.yaml`:

- **`runner`.** GitHub's runner. Its image, `ci/runner/Dockerfile`, adds
  everything the builds need, so that a job installs nothing:
  - Rust, with the Android targets;
  - Flutter, at the app's version;
  - Java 21, the Android SDK and NDK;
  - the Linux app's libraries, ffmpeg, `gh` and `buildctl`.
- **`buildkit`.** BuildKit, rootless, which builds the server's image for the
  runner.

**Limits.** The runner gets no Docker of the host's, and neither container
is privileged. BuildKit only drops Docker's seccomp and AppArmor profiles,
so that it can make its own user namespace. The runner is limited to 10 GB
of memory and 12 CPUs, BuildKit to 8 GB.

**The disk.** Builds share it with whatever else the machine runs, and
linking the server's test programs with debug info, all at once, can stall
everything else on it. So the workflow builds those tests without debug
info and four at a time, and their databases go in the container's
`/dev/shm`, which is Docker's usual 64 MB. Keep both limits. A run uses the
workflow of the tag or branch it runs on, so don't run the workflow again
on v0.1.4 or older: those tags still have the heavy settings.

**Who can run it.** A self-hosted runner runs whatever a workflow asks of
it. This one takes jobs only from this repository, and the release workflow
runs only for tags and for people with write access, never for pull
requests. Keep it so: never let a workflow that a pull request can trigger
use it.

### Setting it up

1. **Build the image** on the machine, from a checkout, or from a copy of
   `ci/runner/`:

   ```bash
   sudo docker build -t modulo-runner:2.338.2 ci/runner
   ```

   The first build takes about 15 minutes, mostly Flutter and the Android
   SDK.

2. **Register the runner**, once. GitHub hands out a registration token,
   good for an hour, to someone allowed to administer the repository. The
   runner keeps what GitHub gives it in the `state` volume:

   ```bash
   gh api -X POST repos/OWNER/modulo-music/actions/runners/registration-token --jq .token \
     | sudo docker run --rm -i \
         -e RUNNER_URL=https://github.com/OWNER/modulo-music -e RUNNER_NAME=nas \
         -v modulo-runner_state:/state \
         modulo-runner:2.338.2 register
   ```

   Where `gh` is on another computer, as with a NAS, ask for the token
   there and pipe it over SSH into the same `sudo docker run ...`:
   `gh api ... --jq .token | ssh nas 'sudo docker run --rm -i ... register'`.
   The token never touches a disk.

   The volume's name is the Compose project's (`modulo-runner`, or
   `ix-modulo-runner` for a TrueNAS app) followed by `_state`. On TrueNAS,
   install the app first and stop it, so that the volume exists under its
   name, then register.

3. **Start it.** Use `docker compose up -d` in `ci/runner/`, or on TrueNAS
   install `ci/runner/compose.yaml` with Apps → Discover Apps → ⋮ → Install
   via YAML. It shows as Idle under the repository's Settings → Actions →
   Runners.

### Keeping it up to date

- **When the app moves to another Flutter,** change `FLUTTER_VERSION` in
  `ci/runner/Dockerfile` and in the workflow, rebuild the image, and
  redeploy the app. The workflow stops with an error while the two differ.
- **The runner updates itself** when GitHub asks it to. A new image, with a
  new `RUNNER_VERSION` and tag, only spares it doing so again after each
  restart. Change the tag in `compose.yaml` to match.
- **Caches** of Dart packages, Gradle's downloads and the server's test
  build live in the `work` volume, and built image layers in `buildkit`.
  Removing either costs only time.

To retire the runner, remove it under Settings → Actions → Runners, then
remove the app and its volumes.
