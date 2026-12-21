# Releasing Modulo

The [release workflow](../.github/workflows/release.yml) tests and builds
from one tag. The [release PC](release-runners.md) runs the tests, builds the
x86-64 server and the Linux, Windows and Android apps, and publishes the
release. For public repositories, GitHub-hosted runners build the ARM64
server and desktop apps, and the Apple apps.

| Artifact | Contents and availability |
|---|---|
| `modulo-server-<version>.tar.gz` | x86-64 Docker archive with the web app. |
| `modulo-server-<version>-arm64.tar.gz` | ARM64 Docker archive with the web app. Required for public releases. |
| `Modulo-<version>-android-arm64.apk` | Android for 64-bit ARM devices. |
| `Modulo-<version>-android-arm32.apk` | Android for 32-bit ARM devices. |
| `Modulo-<version>-linux-x64.tar.gz` | Linux bundle with its own libmpv, and launcher script. |
| `Modulo-<version>-windows-x64.zip` | Windows bundle with `modulo.exe`. |
| `Modulo-<version>-linux-arm64.tar.gz` | Optional Linux bundle for 64-bit ARM. |
| `Modulo-<version>-windows-arm64.zip` | Optional Windows bundle for ARM64 PCs. |
| `Modulo-<version>-ios.ipa` | Optional unsigned iOS app for SideStore. |
| `Modulo-<version>-macos.zip` | Optional ad hoc signed universal macOS app. |
| `sidestore.json` | SideStore source when an IPA or prior source is available. |
| `SHA256SUMS` | SHA-256 digests of the release files. |

See [installation](install.md), [server upgrades](../site/pages/server/upgrading.md)
and [GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions).

## Choosing the version

Use a shared `MAJOR.MINOR.PATCH`. Before 1.0, increment the minor version
for features, behavior or API changes and **every new database migration**.
Reset patch to zero. Use a patch release for fixes alone. A migration
can require a pre-upgrade backup for rollback.

Use 1.0 when others can run and upgrade Modulo without manual steps.
After that, incompatible changes and manual upgrade steps require a major
release. Clients check [capabilities](api.md#authentication-and-capabilities)
for feature support. Android uses the workflow run number as its version code.

## Cutting a release

1. Check [runner readiness](release-runners.md) and [Android signing](#signing-the-android-app).
   For Flutter upgrades, align `FLUTTER_VERSION` in the workflow,
   Dockerfile and Windows installation. The app's Rust bridge is built
   with the version in `app/rust/rust-toolchain.toml`, raised by hand.
2. Set `workspace.package.version` in `Cargo.toml` and run `cargo check`
   to update `Cargo.lock`. The workflow passes that version to Flutter.
3. Keep `latest` as the default image tag in `compose.yaml` and the
   installation examples. Run the [documentation checks](../CONTRIBUTING.md#documentation-checks).
4. Commit as `Modulo X.Y.Z` and push `master`.
5. From the clean release commit at the repository root, verify the
   version and tag in Bash. The workflow rejects a mismatched tag.

```bash
version=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml | head -n 1)
test -n "$version" && git tag "v$version" && git push origin "v$version"
```

For a dry run choose **Actions → Release → Run workflow** on a branch.
Artifacts remain available for a day. A manual tag run can publish with
the publish input enabled. Tag pushes publish automatically once tests
and all required server and app builds pass. Apple and ARM64 desktop build
failures produce warnings and omit the affected downloads. GitHub generates release notes.

### Verify publication

- Compare the tag and its commit with the intended release and workspace
  version. Check the workflow summary for omissions or signing warnings.
- Download all release assets to an empty directory. Run `sha256sum -c SHA256SUMS`
  there and compare the filenames against the table above.
- For public releases, run `docker buildx imagetools inspect "ghcr.io/certainhuman/modulo-music:$version"`.
  Check for both `linux/amd64` and `linux/arm64`. Verify that a signed-out
  client can pull the image.
- Check the published [setup guide](https://certainhuman.github.io/modulo-music/start/server/)
  against the released image and archives. Verify the release links and
  SideStore source when present.

## The Apple apps

The iOS job uses `macos-15` with Xcode 26. The macOS job uses `macos-26`.
Both require the Xcode 26 SDK or later. Update the workflow's `runs-on`
when retiring a runner image. Both jobs skip private repositories.

### iOS

`flutter build ios --release --no-codesign` produces an unsigned app.
The job checks that it has the Rust bridge and libmpv.
Package `Payload/Runner.app` as an IPA. SideStore signs on the device.
Keep the app free of extensions and entitlements for LiveContainer.
If Keychain refuses storage, the [token store](../app/lib/auth/token_store.dart)
uses app preferences.

[The source writer](../ci/sidestore_source.py) reads bundle ID, version,
build number, minimum iOS and usage descriptions from the IPA. It adds
the release URL and size and retains up to 20 versions, newest first.
Without a new IPA, the release carries forward an existing source.
The [SideStore URL](https://github.com/certainhuman/modulo-music/releases/latest/download/sidestore.json)
therefore may point to an earlier app.

### macOS

`flutter build macos` creates a universal app signed ad hoc. The job
verifies the signature, renames it `Modulo.app` and archives with `ditto`
to preserve framework symlinks. It opens the app for 20 seconds to check
that it loads the Rust bridge and libmpv. See [first launch](install.md).

The app runs outside App Sandbox to preserve access to local data across
ad hoc signature changes. Data lives under
`~/Library/Application Support/com.modulomusic.modulo`. Keychain can
prompt again after an update. Generate Apple icons with `app/tool/make_icons.py`.

## libmpv for Linux

media_kit leaves libmpv to the system on Linux, so both Linux jobs build
one with [`ci/libmpv-linux.sh`](../ci/libmpv-linux.sh) and put it in the
bundle with its licenses. [`build.sh`](../ci/libmpv-linux/build.sh) runs in
an AlmaLinux 9 container, for glibc 2.34, and pins every source by version
and SHA-256 or commit: mpv, FFmpeg configured for audio only, libplacebo
and libass. It fails if the library links to more than GTK 3's
libraries, libstdc++ and the sound system's, needs a newer glibc, or
doesn't play the files in `fixtures/audio`. The release PC keeps each
build in `~/.cache/modulo-release/libmpv` until the script changes; the
ARM64 job keeps it in the Actions cache. To update a source, change its
version and its hash or commit.

[`check-linux-bundle.sh`](../ci/check-linux-bundle.sh) then holds the
bundle to RHEL 9, the oldest system it is said to run on. It fails the job
if any file needs a glibc newer than 2.34 or a libstdc++ newer than GCC
11's, or if the app doesn't start in an AlmaLinux 9 container with GTK 3
and no mpv, loading its own libmpv. The app is built against GLib 2.68
(`app/linux/CMakeLists.txt`) for the same reason.

## The ARM64 desktop apps

Flutter builds a desktop app only for the machine it runs on, so GitHub's
`ubuntu-24.04-arm` and `windows-11-arm` runners build these. Both jobs
skip private repositories. They clone Flutter at `FLUTTER_VERSION`, as
flutter-action has no ARM64 SDK. The Windows job opens the app for 20
seconds to check that it loads libmpv. The Linux one is checked as the
x86-64 one is: see [libmpv for Linux](#libmpv-for-linux). It links the
bridge with the LLD that rustc brings, as rustc does on x86-64: GNU ld,
and Ubuntu's older LLD, make glibc 2.39 functions that Rust's standard
library uses only where they exist required.

media_kit ships
libmpv for x86-64 Windows only, so the Windows job puts an ARM64
`libmpv-2.dll` from [shinchiro's builds](https://github.com/shinchiro/mpv-winbuild-cmake)
where media_kit's build looks for one, and checks that every program in
the bundle is ARM64. `LIBMPV` and `LIBMPV_SHA256` in the workflow pin it.
His GitHub releases last a few weeks; the job falls back to his
[SourceForge folder](https://sourceforge.net/projects/mpv-player-windows/files/libmpv/),
which keeps the weekly builds. To move to a newer one, pick a weekly
`mpv-dev-aarch64` archive there and take its SHA-256 from his GitHub
release of the same date.

## The server image on ghcr.io

The release PC builds `linux/amd64`. For public releases, GitHub's
`ubuntu-24.04-arm` runner builds `linux/arm64`. Each runner starts its
container, checks `/health` and the web app files, and runs ffmpeg and
yt-dlp before saving the image.

After a public release, `ghcr` downloads both archives and checks their
SHA-256 sums, architectures and commit labels. It pushes the images to
`ghcr.io/certainhuman/modulo-music` under `<version>-amd64` and
`<version>-arm64`, then checks that the image index lists both digests.
Stable releases publish that index under the full version, `<major>.<minor>`
and `latest`. Prereleases publish the index only under the full version.

Only this job needs `packages: write`. It uses `GITHUB_TOKEN` and a
temporary Docker configuration, then logs out and removes the configuration
even after failure. Rerun this job alone if publication fails after release.

After the first public push, check **Packages → modulo-music → Package
settings**. If the intended public package is private, use **Change visibility**
under **Danger Zone**, choose **Public** and confirm the package name.
Verify anonymous pull access.

## Signing the Android app

Android updates require the original signing key. Without signing secrets
the workflow warns and uses a debug key. Check signing before distributing
APKs as updates.

Generate the keystore **outside the checkout**. Keep a separate protected
backup of the key and credentials. The ignore rules in `app/android`
apply only under that directory.

Run the following from a private directory using Bash, JDK `keytool`,
GNU `base64` and an authenticated GitHub CLI. Confirm the target repository.
Use the prompts for passwords. Avoid backslashes because the build writes
Java properties.

```bash
repo=certainhuman/modulo-music
keytool -genkeypair -v -keystore modulo-release.jks -alias modulo -keyalg RSA -keysize 4096 -validity 10000
gh secret set ANDROID_KEYSTORE_BASE64 --repo "$repo" < <(base64 -w0 modulo-release.jks)
gh secret set ANDROID_KEY_ALIAS --repo "$repo" --body modulo
gh secret set ANDROID_KEYSTORE_PASSWORD --repo "$repo"
gh secret set ANDROID_KEY_PASSWORD --repo "$repo"
```

These commands store the encoded file, alias and passwords in GitHub
Actions secrets. For local signing only, use the ignored
`app/android/key.properties` with `storeFile` set to the absolute external
keystore path, `storePassword`, `keyAlias` and `keyPassword`. Keep the
file and its contents out of commits and logs.
