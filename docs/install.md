# Installing the apps

In a browser, open the server address. In an installed app, enter the
address, select **Connect** and sign in. See the [installation guide](../site/pages/start/apps.md)
for steps and [release files](releasing.md) for naming. Apple and ARM64
desktop downloads depend on those builds succeeding. Check [earlier releases](https://github.com/certainhuman/modulo-music/releases)
if the latest lacks one.

| Platform | Requirements and options |
|---|---|
| Windows x64 or ARM64 | Use the `windows-arm64` ZIP on an ARM PC. Extract the entire ZIP and run `modulo.exe` alongside its support files. |
| Android | Use the ARM64 APK for 64-bit ARM devices or ARM32 for 32-bit devices. Install updates over the existing app. |
| Linux x64 or ARM64 | Use the `linux-arm64` archive on 64-bit ARM. Needs glibc 2.34 or newer (Ubuntu 22.04, Debian 12, Fedora 35, RHEL 9 and later) and GTK 3; it brings its own libmpv. From the extracted folder run `./modulo`. Use `./install.sh` for a launcher, repeat after moving, or run `./install.sh --remove` to remove it. Set `MODULO_TITLE_BAR=system` for desktop decorations. |
| macOS 12 or later | Intel and Apple silicon. The app is signed ad hoc. If you trust the download, follow [Apple's opening instructions](https://support.apple.com/en-us/102445). A changed signature may trigger another Keychain prompt for the saved login. |
| iOS 15 or later | Install the IPA using [SideStore](https://sidestore.io). Allow local network access for LAN servers. Refresh the signature before it expires. LiveContainer controls background playback and local HTTP access for apps running inside it. |
| Browser | The [web app](server.md#web-app) uses the server that served the page. Offline audio downloads require an installed client. |

## Keeping a log

Start in the extracted folder. On Linux use `./modulo --log` or
`./modulo --log="$HOME/modulo.log"`. In Windows PowerShell use
`.\modulo.exe --log`. Reproduce the error and check the printed log path.

- Linux defaults to `~/.local/share/com.modulomusic.modulo/modulo.log`.
- Windows defaults to `%APPDATA%\com.modulomusic\modulo\modulo.log`.

Logging is opt-in. Each run appends app and libmpv messages. A log over
10 MB starts over. Native crashes can end the log abruptly. Check the
terminal output and, on Linux, `coredumpctl info modulo` or `/var/crash`.

Review logs before posting. Remove personal paths, server addresses,
private links and credentials even if automatic redaction ran. Include
only nearby lines, the exact error, steps, platform and app and server versions.
