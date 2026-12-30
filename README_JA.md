<div align="center">
  <img src="assets/icons/app_icon_opaque.png" alt="Hiraukan" width="120" height="120">

# Hiraukan

[Bahasa Indonesia](README.md) | [English](README_EN.md) | **日本語**

Hiraukan は、複数の配信元から ASMR 作品を探して再生・ダウンロードできる独立した Android アプリです。

[![最新の安定版をダウンロード](https://img.shields.io/badge/最新の安定版-ダウンロード-16744A?style=for-the-badge&logo=android&logoColor=white)](https://github.com/Noirero/Iraukan/releases/latest)

[![Flutter](https://img.shields.io/badge/Flutter-3.44.7-02569B?logo=flutter)](https://flutter.dev)
![Platform](https://img.shields.io/badge/Platform-Android%20arm64-lightgrey)
[![ライセンス](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

</div>

**動作環境：** Android arm64（`arm64-v8a`）端末。リリースページの **Assets** から `.apk` ファイルをダウンロードしてインストールしてください。

## 主な機能

- **6 種類の配信元に対応する拡張機能：** ASMR.one、HentaiASMR、JapaneseASMR、ASMR+18、EroVoice、ASMR Hentai。
- **作品を探す：** 配信元を選び、**すべて**、**SFW**、**NSFW** で作品を絞り込めます。
- **作品詳細：** 「Resource Files」でファイルを確認し、お気に入り、マーク、コレクションで作品を整理できます。
- **ローカルライブラリ：** ダウンロードした作品をオフラインで聴けます。
- **VPN Iraukan：** ご自身の WireGuard 設定を使えます。

## ベータ版から安定版への移行

**Hiraukan** は安定版、**Hiraukan Beta** はテスト用の先行版です。両方を同じ端末にインストールできますが、データはアプリごとに保存されます。

1. ベータ版を残したまま安定版をインストールします。両方のアプリで、設定からデータ移行画面（**Settings → Library & Data → Hiraukan data migration**）を開けることを確認します。
2. ベータ版で、ダウンロード済みのファイルを含めるか（**Include downloaded files**）、メタデータのみにするか（**Metadata only**）を選びます。**Export to folder** をタップし、端末の内部ストレージにあるフォルダを選びます。
3. 安定版に既存のデータがあれば、先にバックアップします。**Import migration package** からエクスポートが完了した `.hiraukan` ファイルを開き、データを置き換える前に競合内容を確認します。
4. ベータ版を削除する前に、コレクション、再生位置、移行したファイルを確認します。移行パッケージは暗号化されていないため、他の人がアクセスできない場所に保管してください。

**Android のバックアップ対象：** 自動バックアップと端末間転送で許可されるのは、字幕インデックス（`subtitle_library.db`）とインストール済み拡張機能の ID 一覧（`settings.hive`）だけです。アカウント、PIN のハッシュ、Cookie、トークン、履歴、ダウンロード済みのファイル、VPN 設定は対象外です。詳しくは [Android の移行ガイド](docs/ANDROID_DISTRIBUTION.md)をご覧ください。

## クレジットとライセンス

Hiraukan は Meteor-Sage 氏の [KikoFlu / Kikoeru-Flutter](https://github.com/Meteor-Sage/Kikoeru-Flutter) を基に開発されました。KikoFlu と Kikoeru の開発に携わった皆さんに感謝します。

Hiraukan は [GNU GPLv3](LICENSE) の下で配布されています。
