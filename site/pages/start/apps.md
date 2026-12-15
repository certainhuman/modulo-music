# Install the apps

The apps are on each
[release](https://github.com/certainhuman/modulo-music/releases/latest).
Each asks for the server's address and a sign-in the first time it opens.

=== "Windows"

    1. Download `Modulo-<version>-windows-x64.zip`.
    2. Unpack it anywhere, and run `modulo.exe`.

    To update, unpack the new version over it, or somewhere new.

=== "macOS"

    Runs on macOS 12 or later, on Apple silicon and Intel.

    1. Download `Modulo-<version>-macos.zip`, open it, and move Modulo to
       Applications.
    2. Open it. Modulo isn't signed by a developer Apple knows, so macOS
       stops it the first time, and again for each new version:
        - **macOS 15 and later:** choose **Done** in the warning. Then in
          **System Settings** → **Privacy & Security**, choose **Open
          Anyway** beside the message about Modulo, and confirm with your
          password.
        - **macOS 14 and earlier:** Control-click Modulo in Applications,
          choose **Open**, then **Open** again.
        - **Or in Terminal:** `xattr -dr com.apple.quarantine /Applications/Modulo.app`
    3. Each new version asks once to use the sign-in kept in the Keychain:
       enter your Mac's password and choose **Always Allow**.

=== "Linux"

    1. Install libmpv. On Ubuntu or Debian:

        ```bash
        sudo apt install libmpv-dev mpv
        ```

        Modulo also needs GTK 3 and libsecret, which most desktops have.

    2. Download `Modulo-<version>-linux-x64.tar.gz`, unpack it, and run
       `modulo-<version>/modulo`.

=== "Android"

    1. Download `Modulo-<version>-android-arm64.apk` on the phone
       (`android-arm32` for an older 32-bit phone).
    2. Open it, and allow installing from your browser or file manager when
       Android asks.

    To update, install the new version over it.

=== "iPhone and iPad"

    Modulo isn't on the App Store: [SideStore](https://sidestore.io) installs
    it, signed with your own Apple ID. It needs iOS 15 or later.

    1. Install SideStore, as [its site](https://sidestore.io) explains.
    2. In SideStore's **Sources**, add:

        ```
        https://github.com/certainhuman/modulo-music/releases/latest/download/sidestore.json
        ```

        and install Modulo from it. New versions show there as updates.
    3. The first time Modulo reaches a server on your network, iOS asks to
       find devices on the local network. Allow it, or a server at a local
       address can't be reached.

    With a free Apple ID, SideStore must refresh the app every 7 days, in
    the background or with **Refresh All**. An app left past that won't
    open until it's refreshed; nothing is lost. A free Apple ID signs at
    most 3 apps at once, SideStore among them.

    ??? note "In LiveContainer"
        [LiveContainer](https://github.com/LiveContainer/LiveContainer) runs
        apps inside itself, with no signing of their own. Install Modulo
        there from `Modulo-<version>-ios.ipa`, or from the same source.
        Background playback follows LiveContainer's own settings. There,
        reach your server by its domain name over `https://`: plain `http://`
        works only on the local network.

=== "Web"

    Nothing to install: open the server's address in a browser. The server
    serves the app itself.

    The web app keeps nothing on the device, so there are no
    [downloads](../use/offline.md), and it needs the server to play.

## Keeping a log

If the Windows or Linux app misbehaves, start it with `--log`. It writes
what goes wrong to a file and prints where:

```bash
./modulo-<version>/modulo --log
```

```powershell
.\modulo.exe --log
```

The log goes in `%APPDATA%\com.modulomusic\modulo\modulo.log` on Windows and
`~/.local/share/com.modulomusic.modulo/modulo.log` on Linux. Passwords and
sign-in tokens are left out, so it's safe to share.
