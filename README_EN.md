<div align="center">
  <img src="assets/icons/app_icon_opaque.png" alt="Hiraukan" width="120" height="120">

  # Hiraukan

  English | [日本語](README_JA.md) | [简体中文](README.md)
  
  A cross-platform doujin voice client. Supports self-hosted Kikoeru servers and online services.

  [![Flutter](https://img.shields.io/badge/Flutter-3.44.7-02569B?logo=flutter)](https://flutter.dev)
  [![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-lightgrey)](#)
  [![License](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)


</div>

## Features

### 🎵 Media Playback
- Background playback with automatic caching
- Persistent Mini Player item and playback position
- Playback speed control
- Loop (single / list) and shuffle modes
- Global audio gain with attenuation and amplification
- Audio haptics (Beta): mobile devices vibrate based on audio characteristics
- Multi-format support: audio, video, text, images, PDF, etc.
- Full or selective download with concurrent download management
- Offline download search and sorting
- Local imported work metadata recognition

### 📝 Subtitle System
- Automatic subtitle loading
- Subtitle import, editing, and timing adjustment
- Supports `.vtt`, `.srt`, `.lrc`, `.txt`, `.ass`, `.ssa`, `.sub`, `.idx`, `.sbv`, `.dfxp`, and `.ttml`
- Real-time subtitle / lyric translation during playback
- Translate subtitles for the current playback directly in the player, with immediate display and saving when complete
- Fullscreen lyrics / subtitle display
- Subtitle library (SQLite indexed, fast search)
- Custom save directory with cross-drive copy support

### 🎨 Interface
- Full platform support (Android / iOS / Windows / macOS / Linux)
- Material Design 3
- Liquid Glass navigation and Mini Player, enabled by default on Apple 26+ platforms with a compatible fallback elsewhere
- Landscape mode support
- Light and dark theme
- Title, file directory, and text file translation
- Automatic tag translation (Chinese / English / Japanese)
- Privacy mode
- Rating system
- Recommendations

### 🔍 Search
- Advanced search with multi-tag / exclude-tag support
- Multi-dimensional filtering (tags, rating, release date, etc.)
- Detailed work information display

### 🌐 Internationalization
- 简体中文 / 繁體中文 / English / 日本語 / Русский
- Multi-format, multilingual translation support

### ⚙️ Settings
- Multi-account support
- Custom server address with connection latency testing
- Cache size limit and cleanup strategy
- Theme and color scheme customization
- Separate translation target language setting, with custom target languages in LLM mode
- Playback settings for subtitle-library priority, preferred audio format, preloading, and audio gain
- Extensive UI customization options
- In-app log system (with export)
- Update checker

### 📝 Floating Lyrics
- Available on Android, iOS, Windows, macOS, and Linux
- Android supports lock / unlock and touch passthrough; desktop platforms support click-through mode
- iOS uses system Picture in Picture for floating lyrics

---

## Download

Check [Releases](https://github.com/Noirero/Iraukan/releases) for published Android builds. Hiraukan and Hiraukan Beta use separate app storage. Keep the original installation and downloads. See [Android distribution and backup](docs/ANDROID_DISTRIBUTION.md) for signing, update checks and transfer limits.

## Build from Source

Flutter 3.44.7 · JDK 17

```bash
git clone --branch beta https://github.com/Noirero/Iraukan.git
cd Iraukan
flutter pub get
flutter gen-l10n
flutter run --flavor beta
```

## License

[GPL-3.0](LICENSE) · Based on [KikoFlu / Kikoeru-Flutter](https://github.com/Meteor-Sage/Kikoeru-Flutter) by Meteor-Sage.

[Issues](https://github.com/Noirero/Iraukan/issues)
