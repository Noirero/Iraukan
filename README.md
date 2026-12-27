<div align="center">
  <img src="assets/icons/app_icon_opaque.png" alt="Hiraukan" width="120" height="120">

  # Hiraukan

  [English](README_EN.md) | [日本語](README_JA.md) | 简体中文
  
  一个跨平台同人音声客户端，支持连接 Kikoeru 自建服务器或在线服务

  [![Flutter](https://img.shields.io/badge/Flutter-3.44.7-02569B?logo=flutter)](https://flutter.dev)
  [![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-lightgrey)](#)
  [![License](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)


</div>

## 特性

### 🎵 媒体播放
- 后台播放与自动缓存机制
- 迷你播放器、播放项目与播放进度持久化
- 倍速播放
- 单曲循环、列表循环、随机播放
- 全局音频增益（支持衰减与增强）
- 音频触感反馈(Beta)：移动端根据声音特征控制设备振动
- 多媒体支持：音频、视频、文本、图片、PDF 等
- 支持整个作品或选择性下载，并发下载管理
- 离线下载搜索与排序
- 本地导入作品元数据识别

### 📝 字幕系统
- 自动字幕加载
- 字幕导入、编辑、调轴
- 支持 `.vtt`、`.srt`、`.lrc`、`.txt`、`.ass`、`.ssa`、`.sub`、`.idx`、`.sbv`、`.dfxp`、`.ttml`
- 字幕翻译（播放时实时翻译歌词/台词）
- 播放器内翻译当前播放字幕，完成后立即显示并保存
- 歌词/字幕全屏显示
- 字幕库（SQLite 索引，快速检索）
- 支持保存目录修改，跨硬盘拷贝

### 🎨 界面
- 全平台支持（Android / iOS / Windows / macOS / Linux）
- Material Design 3 设计规范
- 液态玻璃导航栏与迷你播放器；Apple 系 26+ 平台默认开启，其他平台提供兼容模式
- 横屏模式支持
- 明暗主题自适应
- 标题、文件目录、文本文件翻译
- 标签自动翻译（中/英/日）
- 防社死模式
- 评分系统
- 推荐作品功能

### 🔍 搜索
- 高级搜索，支持多标签 / 排除标签
- 多维度筛选（标签、评分、发售日期等）
- 完整作品信息展示

### 🌐 国际化
- 简体中文 / 繁體中文 / English / 日本語 / Русский
- 多形式、多语言翻译支持

### ⚙️ 设置
- 多账户支持
- 自定义服务器地址，可测试连接延迟
- 自定义缓存大小限制与清理策略
- 主题模式、配色方案自由选择
- 翻译目标语言可单独设置，LLM 模式支持自定义目标语言
- 字幕库优先级、音频格式偏好、预加载与音频增益等播放设置
- 丰富的界面自定义选项
- 应用内日志系统（支持导出）
- 更新检查

### 📝 悬浮字幕
- Android、iOS、Windows、macOS、Linux 均支持悬浮字幕
- Android 支持锁定 / 解锁与触控穿透，桌面端支持点击穿透
- iOS 使用系统画中画显示悬浮字幕

---

## 下载

Android 版本可在[项目发布页](https://github.com/Noirero/Iraukan/releases)查看。Hiraukan 与 Hiraukan Beta 可并存，数据独立。请保留原安装及其下载文件。详情请参阅 [Android 分发与备份](docs/ANDROID_DISTRIBUTION.md)。

## 源码构建

Flutter 3.44.7 · JDK 17

```bash
git clone --branch beta https://github.com/Noirero/Iraukan.git
cd Iraukan
flutter pub get
flutter gen-l10n
flutter run --flavor beta
```

## 开源协议

[GPL-3.0](LICENSE) · Based on [KikoFlu / Kikoeru-Flutter](https://github.com/Meteor-Sage/Kikoeru-Flutter) by Meteor-Sage.

[Issues](https://github.com/Noirero/Iraukan/issues)
