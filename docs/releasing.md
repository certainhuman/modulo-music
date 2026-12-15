# Releasing Modulo

A release is a GitHub release of the repository with everything built from
one tag:

| File | What |
|---|---|
| `modulo-server-<version>.tar.gz` | The server's Docker image, with the web app, as `docker save` writes it. Load it with `docker load`; see docs/docker.md. The same image is pushed to ghcr.io (see "The server image on ghcr.io" below). |
| `Modulo-<version>-android-arm64.apk` | The Android app, for phones of the last ten years. |
| `Modulo-<version>-android-arm32.apk` | The Android app, for older 32-bit phones. |
| `Modulo-<version>-linux-x64.tar.gz` | The Linux app: run `modulo-<version>/modulo`. It needs GTK 3, libmpv and libsecret installed. Add `--log` to keep a log (see [Keeping a log](install.md#keeping-a-log)). |
| `Modulo-<version>-windows-x64.zip` | The Windows app: unpack it anywhere and run `modulo.exe`. |
| `Modulo-<version>-ios.ipa` | The iOS app, unsigned, for SideStore to sign and install. |
| `Modulo-<version>-macos.zip` | The macOS app, for Apple silicon and Intel, signed ad hoc. |
| `sidestore.json` | The source SideStore installs and updates the iOS app from. |
| `SHA256SUMS` | The SHA-256 of each. |

[install.md](install.md) says how to install the apps, the iOS and macOS
ones among them. They are only in releases made while the repository is public (see
"The Apple apps" below).

The workflow is `.github/workflows/release.yml`. It runs the server's and the
app's tests, then builds the server image and each app in a job of its own,
on two self-hosted runners on the release PC: one in its WSL Ubuntu 24.04,
one on Windows (see "The release PC" below). The iOS and macOS apps are
built on GitHub's own macOS runners. Once the release is made, the server
image is pushed to GitHub's container registry.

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
  backed up before it is needed too, so back it up before upgrading a
  server to a minor release (see below).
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

1. Set the version in the workspace's `Cargo.toml` (`[workspace.package]`),
   and let Cargo carry it into `Cargo.lock` (any `cargo build` or
   `cargo check` does). The server reports it, and the image is tagged with
   it. The apps are given the same version when they are built, whatever
   `pubspec.yaml` says.
2. Change the image's version where the Docker files and docs name it.
   `git grep -n -F <old MAJOR.MINOR>` finds each:
   - `compose.yaml`: the default of `MODULO_IMAGE`, which
     `docker compose up -d` downloads after a `git pull`;
   - `docs/docker.md`: the tags listed at the top, the Quick start, the
     `MODULO_IMAGE` row, Without Compose, Upgrading's `MAJOR.MINOR` tag,
     the archive in Running it without the registry, the TrueNAS file, and
     the tag in Building;
   - `site/pages/start/server.md`: the two `image:` lines and the note
     under the first.

   `ci/sidestore_source.py`'s usage example can keep its version.
3. Commit, and push `master`.
4. Tag the commit and push the tag:

   ```bash
   git tag v0.2.0
   git push origin v0.2.0
   ```

Between pushing `master` and the image reaching ghcr.io, `compose.yaml`
names an image that isn't there yet, and Compose builds it instead for
anyone who pulls and starts it then.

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
plan, which counts by the hour. GitHub's own runners, which build the Apple
apps, are free for a public repository; for a private one a macOS minute
costs ten Linux ones, so those jobs don't run while it is private.

**When the app moves to another Flutter,** change `FLUTTER_VERSION` in the
workflow and in the `Dockerfile`, which builds the web app, and move the
release PC's own Flutter to it too: the Windows and Android jobs build with
that one, and stop if its version differs. The Apple jobs download the
version the workflow names.

### Upgrading a server

Change `image:` to the new version, `ghcr.io/certainhuman/modulo-music:<version>`,
and recreate the container (`docker compose up -d`, or on TrueNAS, edit the
app and save it); with the repository's `compose.yaml`, `git pull` changes
it. Restarting the container alone keeps the old image.

Where the server can't reach ghcr.io, download `modulo-server-<version>.tar.gz`
from the release and load it instead, as in docs/docker.md, then name
`modulo-server:<version>` in `image:`:

```bash
sudo docker load -i modulo-server-<version>.tar.gz
```

## The Apple apps

Apple's apps can only be built on a Mac with Xcode, and neither runner on
the release PC is one. So the `ios` and `macos` jobs run on GitHub's own
macOS runners, which are free for a public repository: `macos` on
`macos-26`, and `ios` on `macos-15` with its newest Xcode 26 selected, as
GitHub didn't give iOS jobs on `macos-26` a runner. While the
repository is private they would be charged, at ten times the rate of
Linux, so each job has `if: ${{ !github.event.repository.private }}`: it is
skipped, uses no minutes, and the release goes ahead without its file.
Nothing needs changing when the repository becomes public; the next tag
builds them. A dry run (Run workflow, above) builds them too, which is a way
to try them out before a release.

The release also goes ahead, without them, if either Apple job fails, with
a warning on the run; every other build must succeed. When GitHub retires
an image, change `runs-on` in the job that uses it. The plugins need the
Xcode 26 SDK or later.

**iOS.** `flutter build ios --release --no-codesign` makes `Runner.app`
unsigned, and the job zips it as `Payload/Runner.app`, the shape of an
.ipa. No Apple account or certificate is involved: SideStore signs the app
on the phone with its owner's Apple ID. With a free Apple ID that signature
lasts 7 days, so SideStore refreshes it, and a free ID can have only 3 apps
signed at a time, SideStore among them.

The app is kept fit for LiveContainer, which runs unsigned apps inside
itself without their entitlements or extensions: it has no app extensions
(each would also cost a free Apple ID an app ID) and asks for no
entitlements, and if the Keychain refuses the sign-in token, the token goes
into the app's preferences instead (`app/lib/auth/token_store.dart`).

The release job writes `sidestore.json` with `ci/sidestore_source.py`, in
[AltStore's source format](https://faq.altstore.io/developers/make-a-source),
which SideStore reads. The bundle ID, version, build number, minimum iOS
and the permissions the app asks for (its usage descriptions; an unsigned
.ipa has no entitlements) come from the .ipa's own Info.plist, since
SideStore refuses an app that doesn't match its source; size and download
address come from the release. It keeps the versions the previous
release's source listed, newest first, up to 20. A release without an iOS
app carries the previous source on unchanged. So this address always has
the newest, and is the one to add in SideStore:

```text
https://github.com/certainhuman/modulo-music/releases/latest/download/sidestore.json
```

It and the .ipa are only reachable while the repository is public. The
source's icon is `app/ios/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_1024.png`
at the release's tag.

**macOS.** `flutter build macos` makes `modulo.app` for both Apple silicon
and Intel, which Xcode signs ad hoc (`CODE_SIGN_IDENTITY = "-"`): enough for
a Mac to run it, but not a developer ID Gatekeeper trusts, so the first
launch of each version has to be allowed by hand ([install.md](install.md) says how).
Notarizing would need a paid Apple Developer account. The job checks the
signature, renames the app `Modulo.app` and zips it with `ditto`, which
keeps the frameworks' symbolic links.

The app runs outside the App Sandbox (`app/macos/Runner/*.entitlements`).
macOS 14 and later tie a sandboxed app's container to its signature, and an
ad hoc signature changes with every build, so each update would have to be
let into its own settings and downloads. Its data is in
`~/Library/Application Support/com.modulomusic.modulo`. The sign-in token
is in the login keychain, which asks each new version once whether it may
read it, for the same reason.

The app's iOS and macOS icons come from `app/tool/make_icons.py`, as the
other platforms' do.

## The server image on ghcr.io

Once the release is made, the `ghcr` job pushes its server image to
GitHub's container registry as `ghcr.io/<owner>/<repository>`, lowercased:
`ghcr.io/certainhuman/modulo-music`. Each release is tagged `<version>`,
`<major>.<minor>` and `latest`; a pre-release version such as `1.0.0-rc.1`
gets only its own tag. The image is the release's own
`modulo-server-<version>.tar.gz`, downloaded from the release, checked
against `SHA256SUMS` and loaded, then pushed as its `linux/amd64` image
alone: Docker's own store keeps it in an index beside the build's
provenance, and ghcr.io reads the labels (the repository it links the
package to, the description and the license) only from a single image.
Pushing after the release, rather than as soon as the image is built,
means a run whose other builds fail publishes nothing.

It logs in with the run's `GITHUB_TOKEN`, which only this job may use to
write packages (`packages: write`), through a Docker configuration folder
of its own in the job's temporary folder, so the token never reaches the
runner's `~/.docker`; it logs out and deletes the folder at the end, even
when the push fails. Like the Apple jobs it has
`!github.event.repository.private` in its condition, so it is skipped while
the repository is private, and a dry run never pushes. If it fails after
the release is made, re-run that job alone: it takes the image from the
release again.

**Once, after the first push,** check the package's visibility: GitHub may
create a new package private, and then nobody can pull it without signing
in, and `compose.yaml` builds instead. Open the package (the repository's
page → **Packages** → **modulo-music**), then **Package settings** →
**Danger Zone** → **Change visibility** → **Public**, and type the
package's name to confirm. The package page should show the repository
under it, and the description. Later releases keep the visibility.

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
| `pc-wsl`, label `modulo-pc-wsl` | WSL's `Ubuntu-24.04`, in `/srv/ghr/runner` | the tests, the server image, the Linux app, the release, the push to ghcr.io |
| `pc-windows`, label `modulo-pc-windows` | Windows, in `C:\ghr` | the Windows app, the Android app |

Each has only its own label, not GitHub's default `self-hosted`, `Linux` and
the like, so no other workflow, and none of the old tags' (which ask for an
earlier runner's `modulo-linux`), can reach them.

**What the logs show.** A run's logs can be read by anyone who can read the
repository, so everyone once it is public. So the runners are named for
what they are rather than for the PC, and their jobs have homes of their own
outside any user's: `/srv/ghr/home` in WSL, with its own rustup, and
`C:\ghr\home` on Windows, which only Git goes by (so that the checkout
doesn't copy, and name, the user's `.gitconfig`). Each job's "Machine
name", the PC's own name otherwise, is `pc-wsl` or `pc-windows` too: WSL's
hostname is set in `/etc/wsl.conf`, and the Windows runner's `.env` sets
`_CLUSTER_NETWORK_NAME_`, which Windows gives its programs as the
computer's name in place of the PC's own.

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
`C:\ghr\_diag` and, in WSL, `/srv/ghr/runner/_diag`. To restart them, or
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
build, in `/srv/ghr/home/.cache/modulo-release`; Flutter, in the WSL runner's tool cache;
and Cargo's, pub's and Gradle's downloads. The checkout itself is cleaned
for every job, so the apps' own Rust is built afresh each time. To reclaim
the space, delete `/srv/ghr/home/.cache/modulo-release` or run `docker builder prune` in
WSL; the next release is then slower.

**Security.** The runners run whatever the workflow of the pushed tag says,
as the PC's user, and the Android job is given the signing key. Only people
with write access can push a tag or start a run. Never give the workflow a
`pull_request` trigger, which would run other people's code on the PC.

**To retire a runner,** remove it under Settings → Actions → Runners, delete
its scheduled task, end its `Runner.Listener` process, and delete its folder.

## Not on the server's machine

Up to v0.1.5 the tests, the server image and the Android and Linux apps were
built by a self-hosted runner on a small home server, beside the services it
runs. Each kind of build stalled its disk enough that other services timed
out and restarted. Build releases on a machine of their own; loading a
finished image on the server is fine.

That runner is gone. A run uses the workflow of the tag it runs on, so
re-running v0.1.5 or older now waits for a runner that never comes: don't.
(v0.1.5 has no release: its run was canceled.)
