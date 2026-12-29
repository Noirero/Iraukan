<div align="center">
  <img src="assets/icons/app_icon_opaque.png" alt="Hiraukan" width="120" height="120">

  # Hiraukan

  [English](README_EN.md) | 日本語 | [简体中文](README.md)
  
  クロスプラットフォーム同人音声クライアント。Kikoeru 自前サーバーおよびオンラインサービスに対応。

  [![Flutter](https://img.shields.io/badge/Flutter-3.44.7-02569B?logo=flutter)](https://flutter.dev)
  [![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-lightgrey)](#)
  [![License](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)


</div>

## 機能

### 🎵 メディア再生
- バックグラウンド再生と自動キャッシュ
- ミニプレーヤー、再生項目、再生位置の永続化
- 再生速度調整
- リピート（単曲 / リスト）・シャッフル再生
- グローバル音声ゲイン（減衰 / 増幅）
- 音声ハプティクス（Beta）：モバイル端末で音声特徴に応じた振動を制御
- マルチフォーマット対応：音声、動画、テキスト、画像、PDF など
- 作品全体または選択的ダウンロード、並行ダウンロード管理
- オフラインダウンロードの検索・並べ替え
- ローカルインポート作品のメタデータ認識

### 📝 字幕システム
- 字幕自動読み込み
- 字幕のインポート、編集、タイミング調整
- `.vtt`、`.srt`、`.lrc`、`.txt`、`.ass`、`.ssa`、`.sub`、`.idx`、`.sbv`、`.dfxp`、`.ttml` に対応
- 再生中のリアルタイム字幕・歌詞翻訳
- プレイヤー内で再生中字幕を翻訳し、完了後すぐに表示・保存
- 歌詞 / 字幕の全画面表示
- 字幕ライブラリ（SQLite インデックス、高速検索）
- 保存先ディレクトリのカスタマイズ、ドライブ間コピー対応

### 🎨 インターフェース
- 全プラットフォーム対応（Android / iOS / Windows / macOS / Linux）
- Material Design 3
- Liquid Glass ナビゲーションとミニプレーヤー（Apple 系 26+ プラットフォームではデフォルトで有効、その他では互換モードを使用）
- 横画面モード対応
- ライト・ダークテーマ
- タイトル、ファイルディレクトリ、テキストファイルの翻訳
- タグ自動翻訳（中国語 / 英語 / 日本語）
- プライバシーモード
- 評価システム
- おすすめ作品

### 🔍 検索
- 高度な検索（複数タグ / 除外タグ対応）
- 多次元フィルタ（タグ、評価、発売日など）
- 作品情報の詳細表示

### 🌐 多言語対応
- 简体中文 / 繁體中文 / English / 日本語 / Русский
- 多形式・多言語翻訳に対応

### ⚙️ 設定
- マルチアカウント対応
- カスタムサーバーアドレス、接続遅延テスト可能
- キャッシュサイズ制限とクリーンアップ戦略
- テーマ・カラースキームのカスタマイズ
- 翻訳ターゲット言語を個別に設定可能、LLM モードではカスタム言語入力に対応
- 字幕ライブラリ優先度、音声形式、プリロード、音声ゲインなどの再生設定
- 豊富な UI カスタマイズオプション
- アプリ内ログシステム（エクスポート対応）
- アップデートチェック

### 📝 フローティング字幕
- Android、iOS、Windows、macOS、Linux に対応
- Android はロック / アンロックとタッチパススルー、デスクトップはクリック透過に対応
- iOS はシステムのピクチャ・イン・ピクチャを使用

---

## ダウンロード

Android 版は[リリース一覧](https://github.com/Noirero/Iraukan/releases)で確認できます。Hiraukan と Hiraukan Beta は別々にデータを保存します。元のアプリとダウンロードは残してください。詳しくは [Android の配布とバックアップ](docs/ANDROID_DISTRIBUTION.md)を参照してください。

## ソースからビルド

Flutter 3.44.7 · JDK 17

```bash
git clone --branch beta https://github.com/Noirero/Iraukan.git
cd Iraukan
flutter pub get
flutter gen-l10n
flutter run --flavor beta
```

## ライセンス

[GPL-3.0](LICENSE) · Based on [KikoFlu / Kikoeru-Flutter](https://github.com/Meteor-Sage/Kikoeru-Flutter) by Meteor-Sage.

[Issues](https://github.com/Noirero/Iraukan/issues)
