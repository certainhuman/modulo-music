# Install the apps

Open your server's address in a browser to listen immediately. For offline
downloads, choose an installed app below. You'll find the files on the
[latest release](https://github.com/certainhuman/modulo-music/releases/latest).
If an Apple or ARM64 build is missing, check [earlier releases](https://github.com/certainhuman/modulo-music/releases).

In an installed app, enter the address your administrator gave you, select
**Connect** and sign in. If you run the server yourself, see
[first-time setup](first-sign-in.md).

=== "Windows"

    1. Download `Modulo-<version>-windows-x64.zip`, or `windows-arm64` for
       a PC with an ARM processor, such as a Snapdragon laptop.
    2. Extract the ZIP and run `modulo.exe`.

    To update, close Modulo and extract the new ZIP into the same folder.

=== "macOS"

    Runs on macOS 12 or later, on Apple silicon and Intel.

    1. Download `Modulo-<version>-macos.zip`, open it, and move Modulo to
       Applications.
    2. Open Modulo. Each build is signed ad hoc. If macOS blocks it and
       you trust the download, follow
       [Apple's instructions](https://support.apple.com/en-us/102445)
       to open it from **System Settings → Privacy & Security**.
    3. An update may prompt for Keychain access because its signature
       changed. Modulo uses Keychain to retrieve your sign-in token.

=== "Linux"

    Runs on distributions from 2022 on, such as Ubuntu 22.04, Debian 12,
    Fedora and Arch, with a desktop that has GTK 3. Nothing else to install.

    1. Download `Modulo-<version>-linux-x64.tar.gz`, or `linux-arm64` on
       64-bit ARM, unpack it, and run `modulo-<version>/modulo`.
    2. Optional — run `./install.sh` from the extracted folder to add Modulo
       to your application menu. Run it again if you move the folder.

=== "Android"

    1. Download `Modulo-<version>-android-arm64.apk` on the phone
       (`android-arm32` for an older 32-bit phone).
    2. Open it, and allow installing from your browser or file manager when
       Android asks.

    To update, install the new version over it.

=== "iPhone and iPad"

    Use [SideStore](https://sidestore.io) on iOS 15 or later to sign
    and install Modulo with your Apple ID.

    1. Install SideStore, as [its site](https://sidestore.io) explains.
    2. In SideStore, add this URL under **Sources**.

        ```
        https://github.com/certainhuman/modulo-music/releases/latest/download/sidestore.json
        ```

        Install Modulo from that source. SideStore lists new versions there.
    3. The first time Modulo reaches a server on your network, iOS asks to
       find devices on the local network. Allow it, or a server at a local
       address can't be reached.

    With a free Apple ID, refresh the app every seven days. If automatic
    refresh fails, open SideStore and select **Refresh All**. The free
    account limit of three signed apps includes SideStore.

    ??? note "In LiveContainer"
        [LiveContainer](https://github.com/LiveContainer/LiveContainer) runs
        apps inside itself, with no signing of their own. Install Modulo
        there from `Modulo-<version>-ios.ipa`, or from the same source.
        LiveContainer controls background playback. Use your server's
        HTTPS domain for remote access.

=== "Web"

    Open the server's address and sign in. The browser uses that server
    automatically. It can remember pages, your queue and pending changes
    between visits. Audio playback requires the server. For
    [offline downloads](../use/offline.md), use an installed app.

## Keeping a log

On Windows or Linux, open a terminal in the extracted app folder. Start
Modulo with logging enabled and repeat the steps that caused the problem.

```bash
./modulo --log
```

```powershell
.\modulo.exe --log
```

Modulo prints the path to the log. The default is
`%APPDATA%\com.modulomusic\modulo\modulo.log` on Windows and
`~/.local/share/com.modulomusic.modulo/modulo.log` on Linux.

Share only the lines around the error. Check for personal paths, server
addresses, private links and credentials before posting, even though
Modulo hides recognized secrets.
