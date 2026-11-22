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
all on GitHub's runners. Nothing is built on the NAS or any other machine of
yours.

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

**What it costs.** The repository is private, so a run draws on the account's
allowance: on GitHub Free, $12 of compute a month. A Linux runner costs
$0.006 a minute and a Windows one $0.010, and each job rounds up to a whole
minute. Past the allowance it costs money, or stops, as the account's budget
says. The builds are kept for a day, against the 500 MB of artifact storage
that comes with the plan, which counts by the hour.
See [GitHub's billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions).

**When the app moves to another Flutter,** change `FLUTTER_VERSION` in the
workflow and in the `Dockerfile`, which builds the web app.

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

## Never build on the NAS

Up to v0.1.5 the tests, the server image and the Android and Linux apps were
built by a self-hosted runner on the NAS, from `ci/runner/`. Its services
share one SSD. Each kind of build stalled it enough that other apps' workers
lost their leases and restarted, and so did the tests built from scratch
with the lighter settings tried later (no debug info, four links at a time).
So don't give the workflow a self-hosted `runs-on` again.
Loading a finished image there is fine.

A run uses the workflow of the tag or branch it runs on. **Don't re-run the
workflow on v0.1.5 or older:** those tags still ask for the NAS's runner.
(v0.1.5 has no release: its run was cancelled for this.)

To make that impossible, retire the runner: remove it under Settings →
Actions → Runners, then remove its app (`modulo-runner` on TrueNAS) and that
app's volumes. Those tags' runs would then wait for a runner that never comes.
