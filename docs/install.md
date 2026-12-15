# Installing the apps

Each [release](https://github.com/certainhuman/modulo-music/releases) carries
the apps; [releasing.md](releasing.md) lists its files. The iOS and macOS apps
are in releases made since the repository became public. Every app asks for
the server's address and a sign-in when it first opens.

**Windows.** Download `Modulo-<version>-windows-x64.zip`, unpack it anywhere,
and run `modulo.exe`.

**Android.** Install `Modulo-<version>-android-arm64.apk`, or
`Modulo-<version>-android-arm32.apk` on an older 32-bit phone.

**Linux.** Unpack `Modulo-<version>-linux-x64.tar.gz` and run
`modulo-<version>/modulo`. It needs GTK 3, libmpv and libsecret installed:
for libmpv, for example, `sudo apt install libmpv-dev mpv`. Run
`modulo-<version>/install.sh` once to have Modulo among your applications,
and its icon on its windows (KDE shows a "W" without it); again after
moving the folder, and with `--remove` to take it away. Modulo draws its
own title bar; to keep your desktop's, start it with
`MODULO_TITLE_BAR=system`.

**In a browser.** The server serves the web app at its own address, so there
is nothing to install: open the server's address (see
[server.md](server.md#web-app)).

**iPhone and iPad.** Modulo is not on the App Store: SideStore installs it,
signed with your own Apple ID. It needs iOS 15 or later.

1. Install SideStore on the phone, as [its site](https://sidestore.io)
   explains.
2. In SideStore's Sources, add
   `https://github.com/certainhuman/modulo-music/releases/latest/download/sidestore.json`,
   and install Modulo from it. SideStore offers each new release there as an
   update. (Or download `Modulo-<version>-ios.ipa` from a release and open it
   in SideStore.)
3. The first time Modulo reaches a server on your network, iOS asks
   whether it may find devices on the local network. Allow it, or a server
   at a local address can't be reached.

With a free Apple ID, an app SideStore signs works for 7 days, and SideStore
must refresh it before then: in the background, or with Refresh All. An app
left past that won't open until it is refreshed; what it saved stays. A
free Apple ID signs at most 3 apps at a time, SideStore itself among them.
A paid developer account signs for a year.

**In LiveContainer.** LiveContainer, often installed through SideStore,
runs unsigned apps inside itself, so they need no app ID or signing of
their own. Modulo can be installed there from the same `.ipa`, or from the
SideStore source added in LiveContainer. The app has no extensions and asks for no entitlements, which LiveContainer
would not pass on. Background playback and plain `http://` rely on
LiveContainer's own settings instead. They allow playing in the background
and `http://` on the local network, but with local networking allowed, iOS
ignores the setting that would allow it anywhere: reach a server by its
domain name over `https://` there.

**Mac.** Download `Modulo-<version>-macos.zip`, open it, and move Modulo to
Applications. It runs on macOS 12 or later, natively on Apple silicon and
Intel. It is signed ad hoc, not by a developer Apple knows, so macOS stops
it the first time, and again for each new version:

- On macOS 15 and later, open it and choose Done in the warning. Then in
  System Settings → Privacy & Security, choose Open Anyway beside the
  message about Modulo, and confirm with your password.
- On macOS 14 and earlier, Control-click it in Applications, choose Open,
  and Open again.
- Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/Modulo.app`

Each new version also asks once whether it may use the sign-in kept in the
Keychain: enter your Mac's password and choose Always Allow.

## Keeping a log

The app keeps no log unless it is started with `--log`, on Windows or
Linux. With it, the app writes its errors, what it reports while it runs
and what libmpv says to a file, and prints where that is:

```bash
./modulo-<version>/modulo --log                    # Linux
./modulo-<version>/modulo --log="$HOME/modulo.log" # or into a file of your choice
```

```powershell
.\modulo.exe --log
```

Without a file named, the log goes in the app's data folder:
`~/.local/share/com.modulomusic.modulo/modulo.log` on Linux and
`%APPDATA%\com.modulomusic\modulo\modulo.log` on Windows. Each run is added
to the end, and a log past 10 MB starts over. Each line is written to the
file as it happens, so the lines before a crash are there even when the
crash takes the app down. Sign-in tokens, passwords and keys it recognizes
are hidden, so the file can be shared.

A crash inside a native library, such as libmpv or the keyring, ends the log
without saying why. The terminal the app was started from says more, and on
Linux `coredumpctl info modulo` (or `/var/crash` on Ubuntu) has the crash
itself. The macOS app does not pass its command line on to the app's code,
and the Android and web apps have none, so none of them can be asked for a
log.
