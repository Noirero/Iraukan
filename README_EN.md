<div align="center">
  <img src="assets/icons/app_icon_opaque.png" alt="Hiraukan" width="120" height="120">

# Hiraukan

[Bahasa Indonesia](README.md) | **English** | [日本語](README_JA.md)

Hiraukan is a standalone Android app for browsing, listening to and downloading ASMR works from multiple sources.

[![Download the latest stable release](https://img.shields.io/badge/Download-Latest%20stable-16744A?style=for-the-badge&logo=android&logoColor=white)](https://github.com/Noirero/Iraukan/releases/latest)

[![Flutter](https://img.shields.io/badge/Flutter-3.44.7-02569B?logo=flutter)](https://flutter.dev)
![Platform](https://img.shields.io/badge/Platform-Android%20arm64-lightgrey)
[![License](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

</div>

**Requirements:** an Android arm64 (`arm64-v8a`) device. Download the `.apk` file under **Assets** on the release page to install Hiraukan.

## Key features

- **Six source extensions:** ASMR.one, HentaiASMR, JapaneseASMR, ASMR+18, EroVoice and ASMR Hentai.
- **Browse:** choose a source and filter works by **All**, **SFW** or **NSFW**.
- **Work details:** open **Resource Files** to see the files and use **Favorites**, **Mark** or **Collections** to organize works.
- **Local Library:** download works and listen offline.
- **VPN Iraukan:** use your own WireGuard configuration.

## Moving from Beta to Stable

**Hiraukan** is the stable app. **Hiraukan Beta** offers prereleases for testing. You can install both side by side. Each app stores its data separately.

1. Install Stable and keep Beta installed. Check that both apps have **Settings → Library & Data → Hiraukan data migration**.
2. In Beta, choose **Include downloaded files** or **Metadata only**, then tap **Export to folder** and select a folder on primary internal storage.
3. In Stable, back up any existing data first. Tap **Import migration package**, open the completed `.hiraukan` file and review conflicts before replacing any data.
4. Check your collections, listening position and transferred downloads before removing Beta. Keep the migration package private because it is unencrypted.

**Android backup limits:** automatic backup and device transfer rules allow only the subtitle index (`subtitle_library.db`) and installed extension IDs (`settings.hive`). They exclude accounts, PIN hashes, cookies, tokens, history, downloads and VPN configurations. See the [Android migration guide](docs/ANDROID_DISTRIBUTION.md) for details.

## Credits and license

Hiraukan is based on [KikoFlu / Kikoeru-Flutter](https://github.com/Meteor-Sage/Kikoeru-Flutter) by Meteor-Sage. Thanks to the contributors to KikoFlu and Kikoeru.

Hiraukan is distributed under the [GNU GPLv3](LICENSE).
