<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/full-player.webp">
  <img src="docs/images/full-player.gif" width="100%" alt="Modulo’s full player highlights the lyrics of “Discipline” by Nine Inch Nails word by word. The visualizer moves to the beat above the collapsed controls.">
</picture>

<h1 align="center"><img src="app/assets/icon/modulo.svg" width="24" height="24" alt=""> Modulo</h1>

<p align="center">
  <strong><a href="https://certainhuman.github.io/modulo-music/">Documentation</a></strong> ·
  <a href="https://github.com/certainhuman/modulo-music/releases/latest">Downloads</a>
</p>

Modulo is a self-hosted music server. Play your own files, find music on
YouTube Music, and download songs for offline listening. Move playback
from your computer to your phone or invite friends to a listen party.

## Get started

### Install the app

For offline listening, [download the app for your device](https://github.com/certainhuman/modulo-music/releases/latest).
On desktop, save the archive in an empty folder and run the commands there.

**Windows** · PowerShell, with the `x64` or `arm64` ZIP

```powershell
Expand-Archive .\Modulo-*-windows-*.zip .\Modulo
.\Modulo\modulo.exe
```

**macOS 12 or later** · Terminal

```sh
ditto -xk Modulo-*-macos.zip /Applications
open /Applications/Modulo.app
```

**Linux** · with the `x64` or `arm64` archive

```sh
tar -xzf Modulo-*-linux-*.tar.gz && ./modulo-*/modulo
```

**Android** · Open the ARM64 APK on your phone and tap **Install**.
Use the ARM32 APK for a 32-bit device.

**iPhone and iPad** · Add this URL to **Sources** in [SideStore](https://sidestore.io)
and install Modulo.

```text
https://github.com/certainhuman/modulo-music/releases/latest/download/sidestore.json
```

Enter your server address in the app, select **Connect**, and sign in.

[Full installation guide](https://certainhuman.github.io/modulo-music/start/apps/)

### Run your own server with Docker Compose

```yaml
services:
  modulo:
    image: ghcr.io/certainhuman/modulo-music:latest
    restart: unless-stopped
    ports:
      - "4650:4650"
    volumes:
      - ./data:/data
      - ./music:/music
```

[Server setup and first sign-in](https://certainhuman.github.io/modulo-music/start/server/)

---

[Contributing](CONTRIBUTING.md) · [MIT license](LICENSE)

<details>
<summary>Player demo credits and license</summary>

The demo syncs the lyrics and visualizer to the first chorus of “Discipline”
by Nine Inch Nails, from [*The Slip*](https://archive.org/details/nine_inch_nails_the_slip)
(2008). Words and music by Trent Reznor. Art direction by Rob Sheridan and Trent Reznor.

The [original music and artwork](https://wiki.creativecommons.org/Case_Studies/Nine_Inch_Nails_The_Slip),
the animated demo and its still image are licensed under
[CC BY-NC-SA 3.0 US](https://creativecommons.org/licenses/by-nc-sa/3.0/us/).

</details>
