// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Indonesian (`id`).
class SId extends S {
  SId([String locale = 'id']) : super(locale);

  @override
  String get appTitle => 'Hiraukan';

  @override
  String get navHome => 'Beranda';

  @override
  String get navSearch => 'Cari';

  @override
  String get navMy => 'Koleksi Saya';

  @override
  String get navSettings => 'Pengaturan';

  @override
  String get offlineModeMessage =>
      'Mode offline: koneksi jaringan gagal, hanya konten yang sudah diunduh yang dapat diakses';

  @override
  String get retry => 'Coba lagi';

  @override
  String get searchTypeKeyword => 'Kata kunci';

  @override
  String get searchTypeTag => 'Tag';

  @override
  String get searchTypeVa => 'Pengisi Suara';

  @override
  String get searchTypeCircle => 'Circle';

  @override
  String get searchTypeRjNumber => 'Nomor RJ';

  @override
  String get searchHintKeyword => 'Masukkan nama karya atau kata kunci...';

  @override
  String get searchHintTag => 'Masukkan nama tag...';

  @override
  String get searchHintVa => 'Masukkan nama pengisi suara...';

  @override
  String get searchHintCircle => 'Masukkan nama circle...';

  @override
  String get searchHintRjNumber => 'Masukkan nomor...';

  @override
  String get ageRatingAll => 'Semua';

  @override
  String get ageRatingGeneral => 'Semua Umur';

  @override
  String get ageRatingR15 => 'R-15';

  @override
  String get ageRatingAdult => 'Dewasa';

  @override
  String get salesRangeAll => 'All';

  @override
  String get sortRelease => 'Tanggal Rilis';

  @override
  String get sortCreateAt => 'Tanggal Ditambahkan';

  @override
  String get sortCreateDate => 'Tanggal Katalog';

  @override
  String get sortRating => 'Rating';

  @override
  String get sortReviewCount => 'Ulasan';

  @override
  String get sortRandom => 'Acak';

  @override
  String get sortDlCount => 'Penjualan';

  @override
  String get sortPrice => 'Harga';

  @override
  String get sortNsfw => 'All Ages';

  @override
  String get sortUpdatedAt => 'Tanggal Ditandai';

  @override
  String get sortAsc => 'Menaik';

  @override
  String get sortDesc => 'Menurun';

  @override
  String get sortOptions => 'Opsi Pengurutan';

  @override
  String get sortField => 'Urutkan Berdasarkan';

  @override
  String get sortDirection => 'Arah Pengurutan';

  @override
  String get displayModeAll => 'Semua';

  @override
  String get displayModePopular => 'Populer';

  @override
  String get displayModeRecommended => 'Rekomendasi';

  @override
  String get subtitlePriorityHighest => 'Prioritas';

  @override
  String get subtitlePriorityLowest => 'Terakhir';

  @override
  String get translationSourceGoogle => 'Google Translate';

  @override
  String get translationSourceYoudao => 'Youdao Translate';

  @override
  String get translationSourceMicrosoft => 'Microsoft Translate';

  @override
  String get translationSourceLlm => 'Terjemahan LLM';

  @override
  String get progressMarked => 'Ditandai';

  @override
  String get progressListening => 'Sedang Didengar';

  @override
  String get progressListened => 'Sudah Didengar';

  @override
  String get progressReplay => 'Putar Ulang';

  @override
  String get progressPostponed => 'Ditunda';

  @override
  String get loginTitle => 'Masuk';

  @override
  String get register => 'Daftar';

  @override
  String get addAccount => 'Tambah Akun';

  @override
  String get registerAccount => 'Daftarkan Akun';

  @override
  String get username => 'Nama pengguna';

  @override
  String get password => 'Kata sandi';

  @override
  String get serverAddress => 'Alamat Server';

  @override
  String get serverCookie => 'Cookie Server';

  @override
  String get login => 'Masuk';

  @override
  String get loginSuccess => 'Berhasil masuk';

  @override
  String get loginFailed => 'Gagal masuk';

  @override
  String get registerFailed => 'Pendaftaran gagal';

  @override
  String get usernameMinLength => 'Username must be at least 5 characters';

  @override
  String get passwordMinLength => 'Password must be at least 5 characters';

  @override
  String accountAdded(String username) {
    return 'Account \"$username\" has been added';
  }

  @override
  String get testConnection => 'Uji Koneksi';

  @override
  String get testing => 'Menguji...';

  @override
  String get enterServerAddressToTest =>
      'Please enter server address to test connection';

  @override
  String latencyMs(String ms) {
    return '${ms}ms';
  }

  @override
  String get connectionFailed => 'Koneksi gagal';

  @override
  String get guestModeTitle => 'Guest Mode Confirmation';

  @override
  String get guestModeMessage =>
      'Guest mode has limited functionality:\n\n• Cannot mark or rate works\n• Cannot create playlists\n• Cannot sync progress\n\nGuest mode uses a demo account to connect to the server, which may be unstable.';

  @override
  String get continueGuestMode => 'Continue with Guest Mode';

  @override
  String get guestAccountAdded => 'Guest account has been added';

  @override
  String get guestLoginFailed => 'Guest login failed';

  @override
  String get guestMode => 'Guest Mode';

  @override
  String get cancel => 'Batal';

  @override
  String get confirm => 'Konfirmasi';

  @override
  String get close => 'Tutup';

  @override
  String get delete => 'Hapus';

  @override
  String get save => 'Simpan';

  @override
  String get edit => 'Edit';

  @override
  String get add => 'Tambah';

  @override
  String get create => 'Buat';

  @override
  String get ok => 'OK';

  @override
  String get search => 'Cari';

  @override
  String get filter => 'Filter';

  @override
  String get advancedFilter => 'Filter Lanjutan';

  @override
  String get enterSearchContent => 'Masukkan isi pencarian';

  @override
  String get searchTag => 'Cari tag...';

  @override
  String get minRating => 'Min Rating';

  @override
  String minRatingStars(String stars) {
    return '$stars stars';
  }

  @override
  String get searchHistory => 'Riwayat Pencarian';

  @override
  String get clearSearchHistory => 'Hapus Riwayat Pencarian';

  @override
  String get clearSearchHistoryConfirm =>
      'Yakin ingin menghapus semua riwayat pencarian?';

  @override
  String get clear => 'Bersihkan';

  @override
  String get searchHistoryCleared => 'Riwayat pencarian dihapus';

  @override
  String get noSearchHistory => 'Belum ada riwayat pencarian';

  @override
  String get excludeMode => 'Exclude';

  @override
  String get includeMode => 'Include';

  @override
  String includeModeTapAgainHint(String searchType) {
    return 'Include: $searchType (tap again to switch to exclude mode)';
  }

  @override
  String get noResults => 'Tidak ada hasil';

  @override
  String get loadFailed => 'Gagal memuat';

  @override
  String loadFailedWithError(String error) {
    return 'Gagal memuat: $error';
  }

  @override
  String get loading => 'Memuat...';

  @override
  String get calculating => 'Menghitung...';

  @override
  String get getFailed => 'Gagal mengambil data';

  @override
  String get settingsTitle => 'Pengaturan';

  @override
  String get accountManagement => 'Kelola Akun';

  @override
  String get accountManagementSubtitle => 'Kelola beberapa akun dan ganti akun';

  @override
  String get privacyMode => 'Mode Privasi';

  @override
  String get privacyModeEnabled => 'Aktif - informasi pemutaran disembunyikan';

  @override
  String get privacyModeDisabled => 'Nonaktif';

  @override
  String get permissionManagement => 'Kelola Izin';

  @override
  String get permissionManagementSubtitle =>
      'Izin notifikasi dan izin berjalan di latar belakang';

  @override
  String get desktopFloatingLyric => 'Subtitle Mengambang';

  @override
  String get floatingLyricEnabled => 'Aktif - subtitle ditampilkan mengambang';

  @override
  String get floatingLyricDisabled => 'Nonaktif';

  @override
  String get floatingLyricTouch => 'Kunci subtitle mengambang';

  @override
  String get floatingLyricTouchEnabled =>
      'Geser untuk memindahkan, tekan lama untuk mengunci.';

  @override
  String get floatingLyricTouchDisabled =>
      'Terkunci. Tekan lama untuk membuka kunci.';

  @override
  String get floatingLyricClickThrough => 'Floating Lyric Click-Through';

  @override
  String get floatingLyricClickThroughEnabled =>
      'Enabled - Floating lyrics ignore mouse input';

  @override
  String get floatingLyricClickThroughDisabled =>
      'Disabled - Floating lyrics can be dragged';

  @override
  String get floatingFPS => 'Show FPS';

  @override
  String get floatingFPSEnabled =>
      'Enabled - FPS shown at bottom-left of floating window';

  @override
  String get floatingFPSDisabled => 'Disabled';

  @override
  String get floatingNetworkSpeed => 'Show Network Speed';

  @override
  String get floatingNetworkSpeedEnabled =>
      'Enabled - Speed shown at bottom-right of floating window';

  @override
  String get floatingNetworkSpeedDisabled => 'Disabled';

  @override
  String get styleSettings => 'Pengaturan Tampilan';

  @override
  String get styleSettingsSubtitle =>
      'Atur font, warna, transparansi, dan lainnya';

  @override
  String get downloadPath => 'Lokasi Unduhan';

  @override
  String get downloadPathSubtitle => 'Atur lokasi penyimpanan file unduhan';

  @override
  String get maxConcurrentDownloads => 'Maksimum Unduhan Bersamaan';

  @override
  String get maxConcurrentDownloadsSubtitle =>
      'Batasi jumlah tugas unduhan yang berjalan bersamaan';

  @override
  String get cacheManagement => 'Kelola Cache';

  @override
  String currentCache(String size) {
    return 'Cache saat ini: $size';
  }

  @override
  String get themeSettings => 'Pengaturan Tema';

  @override
  String get themeSettingsSubtitle => 'Mode gelap, warna tema, dan lainnya';

  @override
  String get uiSettings => 'Pengaturan Tampilan';

  @override
  String get uiSettingsSubtitle => 'Player, halaman detail, kartu, dan lainnya';

  @override
  String get liquidGlassNavigation => 'Liquid Glass Navigation';

  @override
  String get liquidGlassNavigationDesc =>
      'Glass navigation and mini player; enabled by default on Apple OS 26+.';

  @override
  String get fallbackGlassTransparency => 'Liquid Glass Transparency';

  @override
  String get fallbackGlassTransparencyDesc =>
      'Adjust app-rendered glass transparency.';

  @override
  String get preferenceSettings => 'Preferensi';

  @override
  String get preferenceSettingsSubtitle =>
      'Terjemahan, pemutaran, dan jaringan';

  @override
  String get aboutTitle => 'Tentang';

  @override
  String get unknownVersion => 'Tidak diketahui';

  @override
  String get licenseLoadFailed => 'Gagal memuat file LICENSE';

  @override
  String get licenseEmpty => 'Isi LICENSE kosong';

  @override
  String get failedToLoadAbout => 'Gagal memuat informasi aplikasi';

  @override
  String get newVersionFound => 'Versi Baru Ditemukan';

  @override
  String newVersionAvailable(String version, String current) {
    return '$version available (current: $current)';
  }

  @override
  String get versionInfo => 'Informasi Versi';

  @override
  String currentVersion(String version) {
    return 'Current version: $version';
  }

  @override
  String get checkUpdate => 'Periksa Pembaruan';

  @override
  String get author => 'Pembuat';

  @override
  String get projectRepo => 'Repositori Proyek';

  @override
  String get openSourceLicense => 'Lisensi Open Source';

  @override
  String get cannotOpenLink => 'Tautan tidak dapat dibuka';

  @override
  String openLinkFailed(String error) {
    return 'Failed to open link: $error';
  }

  @override
  String foundNewVersion(String version) {
    return 'Found new version $version';
  }

  @override
  String get view => 'Lihat';

  @override
  String get alreadyLatestVersion => 'Sudah menggunakan versi terbaru';

  @override
  String get checkUpdateFailed =>
      'Gagal memeriksa pembaruan, periksa koneksi jaringan';

  @override
  String get onlineMarks => 'Tanda Online';

  @override
  String get historyRecord => 'Riwayat';

  @override
  String get playlists => 'Daftar Putar';

  @override
  String get downloaded => 'Sudah Diunduh';

  @override
  String get downloadTasks => 'Tugas Unduhan';

  @override
  String get subtitleLibrary => 'Perpustakaan Subtitle';

  @override
  String get all => 'Semua';

  @override
  String get marked => 'Ditandai';

  @override
  String get listening => 'Sedang Didengar';

  @override
  String get listened => 'Sudah Didengar';

  @override
  String get replayMark => 'Putar Ulang';

  @override
  String get postponed => 'Ditunda';

  @override
  String get switchToSmallGrid => 'Switch to small grid view';

  @override
  String get switchToList => 'Switch to list view';

  @override
  String get switchToLargeGrid => 'Switch to large grid view';

  @override
  String get sort => 'Urutkan';

  @override
  String get noPlayHistory => 'Belum ada riwayat pemutaran';

  @override
  String get clearHistory => 'Hapus Riwayat';

  @override
  String get clearHistoryTitle => 'Hapus Riwayat';

  @override
  String get clearHistoryConfirm =>
      'Yakin ingin menghapus semua riwayat pemutaran? Tindakan ini tidak dapat dibatalkan.';

  @override
  String get popularNoSort => 'Popular mode does not support sorting';

  @override
  String get recommendedNoSort => 'Recommended mode does not support sorting';

  @override
  String get showAllWorks => 'Tampilkan semua karya';

  @override
  String get showOnlySubtitled => 'Tampilkan hanya karya dengan subtitle';

  @override
  String selectedCount(int count) {
    return '$count selected';
  }

  @override
  String get selectAll => 'Pilih Semua';

  @override
  String get deselectAll => 'Batalkan Semua Pilihan';

  @override
  String get select => 'Pilih';

  @override
  String get noDownloadTasks => 'Belum ada tugas unduhan';

  @override
  String nFiles(int count) {
    return '$count files';
  }

  @override
  String errorWithMessage(String error) {
    return 'Error: $error';
  }

  @override
  String get pause => 'Jeda';

  @override
  String get resume => 'Lanjutkan';

  @override
  String get deletionConfirmTitle => 'Konfirmasi Hapus';

  @override
  String deletionConfirmMessage(int count) {
    return 'Are you sure you want to delete $count selected download tasks? Downloaded files will also be removed.';
  }

  @override
  String deletedNFiles(int count) {
    return 'Deleted $count files';
  }

  @override
  String get downloadStatusPending => 'Menunggu';

  @override
  String get downloadStatusDownloading => 'Mengunduh';

  @override
  String get downloadStatusCompleted => 'Selesai';

  @override
  String get downloadStatusFailed => 'Gagal';

  @override
  String get downloadStatusPaused => 'Dijeda';

  @override
  String translationFailed(String error) {
    return 'Terjemahan gagal: $error';
  }

  @override
  String copiedToClipboard(String label, String text) {
    return 'Copied $label: $text';
  }

  @override
  String get loadingFileList => 'Memuat daftar file...';

  @override
  String loadFileListFailed(String error) {
    return 'Failed to load file list: $error';
  }

  @override
  String get playlistTitle => 'Daftar Putar';

  @override
  String get noAudioPlaying => 'Tidak ada audio yang sedang diputar';

  @override
  String get playbackSpeed => 'Kecepatan Pemutaran';

  @override
  String get backward10s => 'Mundur 10 detik';

  @override
  String get forward10s => 'Maju 10 detik';

  @override
  String get sleepTimer => 'Timer Tidur';

  @override
  String get repeatMode => 'Mode Ulang';

  @override
  String get repeatOff => 'Mati';

  @override
  String get repeatOne => 'Satu Track';

  @override
  String get repeatAll => 'Semua';

  @override
  String get addMark => 'Tambah Tanda';

  @override
  String get viewDetail => 'Lihat Detail';

  @override
  String get volume => 'Volume';

  @override
  String get sleepTimerTitle => 'Timer Tidur';

  @override
  String get aboutToStop => 'Akan berhenti';

  @override
  String get remainingTime => 'Sisa waktu';

  @override
  String get finishCurrentTrack => 'Berhenti setelah track saat ini selesai';

  @override
  String addMinutes(int min) {
    return '+$min min';
  }

  @override
  String get cancelTimer => 'Batalkan Timer';

  @override
  String get duration => 'Durasi';

  @override
  String get specifyTime => 'Tentukan Waktu';

  @override
  String get selectTimerDuration => 'Pilih durasi timer';

  @override
  String get selectStopTime => 'Pilih waktu untuk menghentikan pemutaran';

  @override
  String get markWork => 'Tandai Karya';

  @override
  String get addToPlaylist => 'Tambah ke Daftar Putar';

  @override
  String get remove => 'Hapus';

  @override
  String get createPlaylist => 'Buat Daftar Putar';

  @override
  String get addPlaylist => 'Tambah Daftar Putar';

  @override
  String get playlistName => 'Nama Daftar Putar';

  @override
  String get enterPlaylistName => 'Masukkan nama';

  @override
  String get privacySetting => 'Pengaturan Privasi';

  @override
  String get playlistDescription => 'Deskripsi (opsional)';

  @override
  String get addDescription => 'Tambah deskripsi';

  @override
  String get enterPlaylistNameWarning => 'Please enter a playlist name';

  @override
  String get enterPlaylistLink => 'Please enter a playlist link';

  @override
  String get switchAccountTitle => 'Switch Account';

  @override
  String switchAccountConfirm(String username) {
    return 'Are you sure you want to switch to account \"$username\"?';
  }

  @override
  String switchedToAccount(String username) {
    return 'Switched to account: $username';
  }

  @override
  String get switchFailed => 'Switch failed, please check account info';

  @override
  String switchFailedWithError(String error) {
    return 'Switch failed: $error';
  }

  @override
  String get noAccounts => 'No accounts';

  @override
  String get tapToAddAccount =>
      'Tap the button in the bottom right to add an account';

  @override
  String get currentAccount => 'Current Account';

  @override
  String get switchAction => 'Switch';

  @override
  String get deleteAccount => 'Delete Account';

  @override
  String deleteAccountConfirm(String username) {
    return 'Are you sure you want to delete account \"$username\"? This action cannot be undone.';
  }

  @override
  String get accountDeleted => 'Account deleted';

  @override
  String deletionFailedWithError(String error) {
    return 'Deletion failed: $error';
  }

  @override
  String get subtitleLibraryPriority => 'Prioritas pencarian subtitle';

  @override
  String get selectSubtitlePriority => 'Kapan perpustakaan subtitle diperiksa?';

  @override
  String get subtitlePriorityHighestDesc =>
      'Periksa perpustakaan sebelum sumber online dan unduhan.';

  @override
  String get subtitlePriorityLowestDesc =>
      'Periksa sumber online dan unduhan sebelum perpustakaan.';

  @override
  String get defaultSortSettings => 'Urutan bawaan Beranda';

  @override
  String get defaultSortUpdated => 'Default sort updated';

  @override
  String get translationSourceSettings => 'Layanan terjemahan';

  @override
  String get selectTranslationProvider => 'Pilih layanan terjemahan:';

  @override
  String get translationTargetLanguage => 'Bahasa tujuan';

  @override
  String get autoSaveTranslatedLyrics => 'Simpan terjemahan otomatis';

  @override
  String get autoSaveTranslatedLyricsDesc =>
      'Simpan hasil ke perpustakaan subtitle agar dapat dibuka lagi.';

  @override
  String get selectTranslationTargetLanguage => 'Pilih bahasa tujuan:';

  @override
  String get translationLanguageFollowApp => 'Follow App Language';

  @override
  String get translationLanguageZhHans => 'Simplified Chinese';

  @override
  String get translationLanguageZhHant => 'Traditional Chinese';

  @override
  String get translationLanguageEnglish => 'English';

  @override
  String get translationLanguageJapanese => 'Japanese';

  @override
  String get translationLanguageRussian => 'Russian';

  @override
  String get translationLanguageCustom => 'Custom';

  @override
  String get translationCustomTargetLanguage => 'Custom Target Language';

  @override
  String get translationCustomLanguageHint => 'Language name, e.g. Korean';

  @override
  String translationCustomLanguageLabel(String value) {
    return 'Custom: $value';
  }

  @override
  String get translationCustomTargetRequiresLlm => 'Requires LLM translation';

  @override
  String get needsConfiguration => 'Needs configuration';

  @override
  String get llmTranslation => 'LLM Translation';

  @override
  String get goToConfigure => 'Configure';

  @override
  String get subtitlePrioritySettingSubtitle => 'Subtitle library priority';

  @override
  String get defaultSortSettingTitle => 'Default sort for home page';

  @override
  String get translationSource => 'Layanan terjemahan';

  @override
  String get llmSettings => 'LLM Settings';

  @override
  String get llmSettingsSubtitle => 'API URL, protocol, key, and model';

  @override
  String get audioFormatPreference => 'Prioritas format audio';

  @override
  String get audioFormatSubtitle => 'Audio format priority';

  @override
  String get audioTapPlaylistMode => 'Saat audio diketuk';

  @override
  String get selectAudioTapPlaylistMode =>
      'Pilih perubahan antrean saat audio diketuk:';

  @override
  String get audioTapPlaylistModeReplace => 'Ganti antrean';

  @override
  String get audioTapPlaylistModeReplaceDescription =>
      'Ganti antrean dengan semua audio yang dapat diputar dalam folder ini.';

  @override
  String get audioTapPlaylistModeAppendDirectory => 'Tambahkan folder';

  @override
  String get audioTapPlaylistModeAppendDirectoryDescription =>
      'Tambahkan semua audio dalam folder ini tanpa menggandakan trek.';

  @override
  String get audioTapPlaylistModeAppendSingle => 'Tambahkan satu audio';

  @override
  String get audioTapPlaylistModeAppendSingleDescription =>
      'Tambahkan hanya audio yang diketuk tanpa menggandakan trek.';

  @override
  String get audioTapPlaylistModeAppendChip => 'Append Mode';

  @override
  String get audioTapPlaylistModeAppendSingleChip => 'Single-Audio Append Mode';

  @override
  String get preloadNextTitle => 'Persiapkan trek berikutnya';

  @override
  String get preloadNextSubtitle =>
      'Preload the next track to cache before the current one ends to avoid playback gaps';

  @override
  String get selectPreloadThreshold =>
      'Mulai memuat trek berikutnya saat sisa waktu mencapai:';

  @override
  String get preloadOptionOff => 'Mati';

  @override
  String preloadOptionSeconds(int seconds) {
    return '$seconds detik';
  }

  @override
  String get preloadOptionCustom => 'Atur sendiri';

  @override
  String get preloadCustomInputTitle => 'Sisa waktu';

  @override
  String get preloadCustomInputHint => 'Detik (1–300)';

  @override
  String get preloadCustomInputRangeError => 'Masukkan angka antara 1 dan 300';

  @override
  String preloadCustomValueLabel(int value) {
    return '$value detik';
  }

  @override
  String get keepScreenAwake => 'Biarkan layar menyala';

  @override
  String get keepScreenAwakeDesc => 'Cegah layar mati selama pemutaran.';

  @override
  String get audioHaptics => 'Getaran audio (Beta)';

  @override
  String get audioHapticsDesc =>
      'Ikuti irama audio yang diunduh saat aplikasi terbuka.';

  @override
  String get audioHapticsIntensity => 'Intensitas';

  @override
  String get audioGain => 'Penguatan audio';

  @override
  String get audioGainDesc =>
      '0 dB mempertahankan suara asli. Penguatan berlebihan bisa merusak suara atau pendengaran.';

  @override
  String get audioGainAttenuationDesc =>
      'Kurangi tingkat suara. 0 dB mempertahankan suara asli.';

  @override
  String get audioGainPassthroughDesc =>
      'Tidak tersedia saat penerusan audio aktif.';

  @override
  String get blockingSettings => 'Blocking Settings';

  @override
  String get blockingSettingsSubtitle =>
      'Blocked tags, voice actors, and circles';

  @override
  String get audioPassthrough => 'Penerusan audio (Beta)';

  @override
  String get audioPassthroughDescWindows =>
      'Use WASAPI exclusive output (restart required)';

  @override
  String get audioPassthroughDescMac => 'Use CoreAudio exclusive output';

  @override
  String get audioPassthroughDisableDesc => 'Disable audio passthrough mode';

  @override
  String get warning => 'Warning';

  @override
  String get audioPassthroughWarning =>
      'Fitur ini masih diuji dan dapat menghasilkan suara tak terduga. Aktifkan?';

  @override
  String get exclusiveModeEnabled =>
      'Exclusive mode enabled (restart required)';

  @override
  String get audioPassthroughEnabled => 'Audio passthrough mode enabled';

  @override
  String get audioPassthroughDisabled => 'Audio passthrough mode disabled';

  @override
  String get tagVoteSupport => 'Support';

  @override
  String get tagVoteOppose => 'Oppose';

  @override
  String get tagVoted => 'Voted';

  @override
  String get votedSupport => 'Voted support';

  @override
  String get votedOppose => 'Voted oppose';

  @override
  String get voteCancelled => 'Vote cancelled';

  @override
  String voteFailed(String error) {
    return 'Vote failed: $error';
  }

  @override
  String get blockThisTag => 'Block this tag';

  @override
  String get copyTag => 'Copy Tag';

  @override
  String get addTag => 'Add Tag';

  @override
  String loadTagsFailed(String error) {
    return 'Failed to load tags: $error';
  }

  @override
  String get selectAtLeastOneTag => 'Please select at least one tag';

  @override
  String get tagSubmitSuccess =>
      'Tags submitted successfully, awaiting server processing';

  @override
  String get bindEmailFirst =>
      'Please go to www.asmr.one to bind your email first';

  @override
  String selectedNTags(int count) {
    return 'Selected $count tags:';
  }

  @override
  String get noMatchingTags => 'No matching tags found';

  @override
  String get loadFailedRetry => 'Load failed, tap to retry';

  @override
  String get refresh => 'Refresh';

  @override
  String get playlistPrivacyPrivate => 'Private';

  @override
  String get playlistPrivacyUnlisted => 'Unlisted';

  @override
  String get playlistPrivacyPublic => 'Public';

  @override
  String get systemPlaylistMarked => 'My Marked';

  @override
  String get systemPlaylistLiked => 'My Liked';

  @override
  String totalNWorks(int count) {
    return '$count works';
  }

  @override
  String pageNOfTotal(int current, int total) {
    return 'Page $current / $total';
  }

  @override
  String get translateTitle => 'Translate';

  @override
  String get translateDescription => 'Translate Description';

  @override
  String get translating => 'Translating...';

  @override
  String translationFallbackNotice(String source) {
    return 'Translation failed, auto-switched to $source';
  }

  @override
  String get tagLabel => 'Tags';

  @override
  String get vaLabel => 'Voice Actors';

  @override
  String get circleLabel => 'Circle';

  @override
  String get releaseDate => 'Release Date';

  @override
  String get ratingLabel => 'Rating';

  @override
  String get salesLabel => 'Sales';

  @override
  String get priceLabel => 'Price';

  @override
  String get durationLabel => 'Duration';

  @override
  String get ageRatingLabel => 'Age Rating';

  @override
  String get hasSubtitle => 'Has Subtitle';

  @override
  String get noSubtitle => 'No Subtitle';

  @override
  String get description => 'Description';

  @override
  String get fileList => 'File List';

  @override
  String get series => 'Series';

  @override
  String get settingsLanguage => 'Bahasa';

  @override
  String get settingsLanguageSubtitle => 'Ubah bahasa tampilan';

  @override
  String get languageSystem => 'Ikuti Sistem';

  @override
  String get languageZh => '简体中文';

  @override
  String get languageZhTw => '繁體中文';

  @override
  String get languageEn => 'English';

  @override
  String get languageJa => '日本語';

  @override
  String get languageRu => 'Русский';

  @override
  String get themeModeDark => 'Dark Mode';

  @override
  String get themeModeLight => 'Light Mode';

  @override
  String get themeModeSystem => 'Follow System';

  @override
  String get colorSchemeOceanBlue => 'Ocean Blue';

  @override
  String get colorSchemeForestGreen => 'Forest Green';

  @override
  String get colorSchemeSunsetOrange => 'Sunset Orange';

  @override
  String get colorSchemeLavenderPurple => 'Lavender Purple';

  @override
  String get colorSchemeSakuraPink => 'Sakura Pink';

  @override
  String get colorSchemeDynamic => 'Dynamic Color';

  @override
  String get noData => 'No data';

  @override
  String get unknownError => 'Unknown error';

  @override
  String get networkError => 'Network error';

  @override
  String get timeout => 'Request timeout';

  @override
  String get playAll => 'Play All';

  @override
  String get download => 'Download';

  @override
  String get downloadAll => 'Download All';

  @override
  String get downloading => 'Downloading';

  @override
  String get downloadComplete => 'Download complete';

  @override
  String get downloadFailed => 'Download failed';

  @override
  String get startDownload => 'Starting download';

  @override
  String get confirmDeleteDownload =>
      'Are you sure you want to delete this download? The downloaded file will also be removed.';

  @override
  String get deletedSuccessfully => 'Deleted successfully';

  @override
  String get scanSubtitleLibrary => 'Scan Subtitle Library';

  @override
  String get scanning => 'Scanning...';

  @override
  String get scanComplete => 'Scan complete';

  @override
  String get noSubtitleFiles => 'No subtitle files found';

  @override
  String subtitleFilesFound(int count) {
    return 'Found $count subtitle files';
  }

  @override
  String get selectDirectory => 'Select Directory';

  @override
  String get privacyModeSettings => 'Privacy Mode Settings';

  @override
  String get blurCover => 'Blur Cover';

  @override
  String get maskTitle => 'Mask Title';

  @override
  String get customTitle => 'Custom Title';

  @override
  String get privacyModeDesc =>
      'Hide playback information in system notifications and media controls';

  @override
  String get audioFormatSettingsTitle => 'Audio Format Settings';

  @override
  String get preferredFormat => 'Preferred Format';

  @override
  String get cacheSizeLimit => 'Batas ukuran cache';

  @override
  String get llmApiUrl => 'API URL';

  @override
  String get llmApiKey => 'API Key';

  @override
  String get llmModel => 'Model';

  @override
  String get llmPrompt => 'System Prompt';

  @override
  String get llmConcurrency => 'Concurrency';

  @override
  String get llmTestTranslation => 'Test Translation';

  @override
  String get llmTestSuccess => 'Test successful';

  @override
  String get llmTestFailed => 'Test failed';

  @override
  String get subtitleTimingAdjustment => 'Subtitle Timing Adjustment';

  @override
  String get playerLyricStyle => 'Tampilan Subtitle Pemutar';

  @override
  String get floatingLyricStyle => 'Floating Lyrics Style';

  @override
  String get fontSize => 'Ukuran huruf';

  @override
  String get fontColor => 'Font Color';

  @override
  String get backgroundColor => 'Background Color';

  @override
  String get transparency => 'Transparency';

  @override
  String get windowSize => 'Window Size';

  @override
  String get playerButtonSettings => 'Urutan tombol pemutar';

  @override
  String get showButton => 'Show Button';

  @override
  String get buttonOrder => 'Button Order';

  @override
  String get workCardDisplaySettings => 'Tampilan kartu karya';

  @override
  String get showTags => 'Show Tags';

  @override
  String get showVa => 'Show Voice Actors';

  @override
  String get showRating => 'Show Rating';

  @override
  String get showPrice => 'Show Price';

  @override
  String get cardSize => 'Card Size';

  @override
  String get compact => 'Compact';

  @override
  String get medium => 'Medium';

  @override
  String get full => 'Full';

  @override
  String get workDetailDisplaySettings => 'Informasi halaman detail';

  @override
  String get infoSectionVisibility => 'Info Section Visibility';

  @override
  String get imageSize => 'Image Size';

  @override
  String get showMetadata => 'Show Metadata';

  @override
  String get relatedRecommendations => 'Related Works';

  @override
  String get showTab => 'Show Tab';

  @override
  String get tabOrder => 'Tab Order';

  @override
  String get blockedItems => 'Konten yang diblokir';

  @override
  String get blockedTags => 'Blocked Tags';

  @override
  String get blockedVas => 'Blocked Voice Actors';

  @override
  String get blockedCircles => 'Blocked Circles';

  @override
  String get unblock => 'Unblock';

  @override
  String get noBlockedItems => 'No blocked items';

  @override
  String get clearCache => 'Bersihkan cache';

  @override
  String get clearCacheConfirm => 'Are you sure you want to clear all cache?';

  @override
  String get cacheCleared => 'Cache dibersihkan';

  @override
  String get imagePreview => 'Image Preview';

  @override
  String get saveImage => 'Save Image';

  @override
  String get imageSaved => 'Image saved';

  @override
  String get saveImageFailed => 'Save failed';

  @override
  String get logout => 'Logout';

  @override
  String get logoutConfirm => 'Are you sure you want to logout?';

  @override
  String get openInBrowser => 'Open in Browser';

  @override
  String get copyLink => 'Copy Link';

  @override
  String get linkCopied => 'Link copied';

  @override
  String get ratingDistribution => 'Rating Distribution';

  @override
  String reviewsCount(int count) {
    return '$count reviews';
  }

  @override
  String ratingsCount(int count) {
    return '$count ratings total';
  }

  @override
  String get myReviews => 'My Reviews';

  @override
  String get noReviews => 'No reviews';

  @override
  String get writeReview => 'Write Review';

  @override
  String get editReview => 'Edit Review';

  @override
  String get deleteReview => 'Delete Review';

  @override
  String get deleteReviewConfirm =>
      'Are you sure you want to delete this review?';

  @override
  String get reviewDeleted => 'Review deleted';

  @override
  String get reviewContent => 'Review content';

  @override
  String get enterReviewContent => 'Enter review content...';

  @override
  String get submitReview => 'Submit';

  @override
  String get reviewSubmitted => 'Review submitted';

  @override
  String reviewFailed(String error) {
    return 'Review failed: $error';
  }

  @override
  String get notificationPermission => 'Izin notifikasi';

  @override
  String get mediaPermission => 'Media Library Permission';

  @override
  String get storagePermission => 'Storage Permission';

  @override
  String get granted => 'Granted';

  @override
  String get denied => 'Denied';

  @override
  String get requestPermission => 'Minta izin';

  @override
  String get localDownloads => 'Local Downloads';

  @override
  String get offlinePlayback => 'Offline Playback';

  @override
  String get noDownloadedWorks => 'No downloaded works';

  @override
  String get updateAvailable => 'Update Available';

  @override
  String get ignoreThisVersion => 'Ignore this version';

  @override
  String get remindLater => 'Remind Later';

  @override
  String get updateNow => 'Update Now';

  @override
  String get fetchFailed => 'Gagal mengambil data';

  @override
  String operationFailedWithError(String error) {
    return 'Operation failed: $error';
  }

  @override
  String get aboutSubtitle => 'Check updates, licenses, etc.';

  @override
  String get currentCacheSize => 'Current Cache Size';

  @override
  String cacheLimitLabelMB(int size) {
    return 'Limit: ${size}MB';
  }

  @override
  String get cacheUsagePercent => 'Terpakai';

  @override
  String get autoCleanTitle => 'Pembersihan otomatis';

  @override
  String get autoCleanDescription =>
      'Saat melewati batas, cache yang paling lama tidak dipakai dihapus hingga pemakaian turun ke 80%.';

  @override
  String get autoCleanDescriptionShort =>
      '• Cache is auto-cleaned when exceeding the limit\n• Deletes until cache drops to 80% of limit';

  @override
  String get confirmClear => 'Konfirmasi penghapusan';

  @override
  String get confirmClearCacheMessage =>
      'Hapus semua cache? Tindakan ini tidak dapat dibatalkan.';

  @override
  String clearCacheFailedWithError(String error) {
    return 'Clear cache failed: $error';
  }

  @override
  String get hasNewVersion => 'New version';

  @override
  String get themeMode => 'Theme Mode';

  @override
  String get colorTheme => 'Color Theme';

  @override
  String get themePreview => 'Theme Preview';

  @override
  String get themeModeSystemDesc =>
      'Automatically adapt to system dark/light mode';

  @override
  String get themeModeLightDesc => 'Always use light theme';

  @override
  String get themeModeDarkDesc => 'Always use dark theme';

  @override
  String get colorSchemeOceanBlueDesc => 'Blue, blue, blue!';

  @override
  String get colorSchemeSakuraPinkDesc => '( ゜- ゜)つロ Cheers~';

  @override
  String get colorSchemeSunsetOrangeDesc => 'Themes are a must ✍🏻✍🏻✍🏻';

  @override
  String get colorSchemeLavenderPurpleDesc => 'Bro, bro...';

  @override
  String get colorSchemeForestGreenDesc => 'Green, green, green';

  @override
  String get colorSchemeDynamicDesc =>
      'Use wallpaper colors from system (Android 12+)';

  @override
  String get primaryContainer => 'Primary Container';

  @override
  String get secondaryContainer => 'Secondary Container';

  @override
  String get tertiaryContainer => 'Tertiary Container';

  @override
  String get surfaceColor => 'Surface';

  @override
  String get playerButtonSettingsSubtitle => 'Player button order';

  @override
  String get playerLyricStyleSubtitle => 'Mini and fullscreen lyric styles';

  @override
  String get workDetailDisplaySubtitle => 'Detail page content';

  @override
  String get workCardDisplaySubtitle => 'Work card content';

  @override
  String get myTabsDisplaySubtitle => 'Tabs shown on My';

  @override
  String get pageSizeSettings => 'Jumlah karya per halaman';

  @override
  String pageSizeCurrent(int size) {
    return '$size karya per halaman';
  }

  @override
  String currentSettingLabel(String value) {
    return 'Saat ini: $value';
  }

  @override
  String setToValue(String value) {
    return 'Set to: $value';
  }

  @override
  String get llmConfigRequiredMessage =>
      'LLM translation requires an API Key. Please configure it in settings first.';

  @override
  String get autoSwitchedToLlm => 'Auto-switched to: LLM Translation';

  @override
  String get translationDescGoogle => 'Memerlukan layanan Google';

  @override
  String get translationDescYoudao => 'Menggunakan jaringan saat ini';

  @override
  String get translationDescMicrosoft => 'Menggunakan jaringan saat ini';

  @override
  String get translationDescLlm =>
      'Memerlukan API yang kompatibel dengan OpenAI';

  @override
  String get audioPassthroughDescAndroid =>
      'Kirim audio AC3/DTS langsung ke dekoder eksternal.';

  @override
  String get permissionExplanation => 'Kegunaan izin';

  @override
  String get backgroundRunningPermission => 'Izin berjalan di latar belakang';

  @override
  String get notificationPermissionDesc =>
      'Tampilkan pemberitahuan dan kontrol pemutar di layar kunci dan bilah notifikasi.';

  @override
  String get backgroundRunningPermissionDesc =>
      'Kecualikan aplikasi dari penghematan baterai agar audio tetap diputar.';

  @override
  String get notificationGrantedStatus =>
      'Diizinkan menampilkan notifikasi dan kontrol pemutar';

  @override
  String get notificationDeniedStatus =>
      'Belum diizinkan. Ketuk untuk meminta izin.';

  @override
  String get backgroundGrantedStatus => 'Diizinkan berjalan di latar belakang';

  @override
  String get backgroundDeniedStatus =>
      'Not granted - Tap to request permission';

  @override
  String get notificationPermissionGranted => 'Izin notifikasi diberikan';

  @override
  String get notificationPermissionDenied => 'Izin notifikasi ditolak';

  @override
  String requestNotificationFailed(String error) {
    return 'Failed to request notification permission: $error';
  }

  @override
  String get backgroundPermissionGranted =>
      'Izin berjalan di latar belakang diberikan';

  @override
  String get backgroundPermissionDenied =>
      'Izin berjalan di latar belakang ditolak';

  @override
  String requestBackgroundFailed(String error) {
    return 'Failed to request background permission: $error';
  }

  @override
  String permissionRequired(String permission) {
    return 'Diperlukan: $permission';
  }

  @override
  String permissionPermanentlyDenied(String permission) {
    return '$permission ditolak secara permanen. Izinkan lewat pengaturan perangkat.';
  }

  @override
  String get openSettings => 'Buka pengaturan perangkat';

  @override
  String get permissionsAndroidOnly =>
      'Permission management is only available on Android';

  @override
  String get permissionsNotNeeded =>
      'Other platforms do not require manual permission management';

  @override
  String get refreshPermissionStatus => 'Perbarui status izin';

  @override
  String deleteFileConfirm(String fileName) {
    return 'Are you sure you want to delete \"$fileName\"?';
  }

  @override
  String deleteSelectedFilesConfirm(int count) {
    return 'Are you sure you want to delete $count selected files?';
  }

  @override
  String get deleted => 'Deleted';

  @override
  String cannotOpenFolder(String path) {
    return 'Cannot open folder: $path';
  }

  @override
  String openFolderFailed(String error) {
    return 'Failed to open folder: $error';
  }

  @override
  String get reloadingFromDisk => 'Reloading from disk...';

  @override
  String get refreshComplete => 'Refresh complete';

  @override
  String refreshFailed(String error) {
    return 'Refresh failed: $error';
  }

  @override
  String deleteSelectedWorksConfirm(int count) {
    return 'Are you sure you want to delete $count selected works?';
  }

  @override
  String partialDeleteFailed(String error) {
    return 'Partial deletion failed: $error';
  }

  @override
  String deletedNOfTotal(int success, int total) {
    return 'Deleted $success/$total tasks';
  }

  @override
  String deleteFailedWithError(String error) {
    return 'Deletion failed: $error';
  }

  @override
  String get noWorkMetadataForOffline =>
      'This download has no saved work details and cannot be viewed offline';

  @override
  String openWorkDetailFailed(String error) {
    return 'Failed to open work detail: $error';
  }

  @override
  String get noLocalDownloads => 'No local downloads';

  @override
  String get exitSelection => 'Exit selection';

  @override
  String get reload => 'Reload';

  @override
  String get openFolder => 'Open Folder';

  @override
  String get playlistLink => 'Playlist Link';

  @override
  String get playlistLinkHint =>
      'Paste playlist link, e.g.:\nhttps://www.asmr.one/playlist?id=...';

  @override
  String get unrecognizedPlaylistLink => 'Unrecognized playlist link or ID';

  @override
  String get addingPlaylist => 'Adding playlist...';

  @override
  String get playlistAddedSuccess => 'Playlist added successfully';

  @override
  String get addFailed => 'Add failed';

  @override
  String get playlistNotFound => 'Playlist does not exist or has been deleted';

  @override
  String get noPermissionToAccessPlaylist =>
      'No permission to access this playlist';

  @override
  String get networkConnectionFailed =>
      'Network connection failed, please check network';

  @override
  String addFailedWithError(String error) {
    return 'Add failed: $error';
  }

  @override
  String get creatingPlaylist => 'Creating playlist...';

  @override
  String playlistCreatedSuccess(String name) {
    return 'Playlist \"$name\" created successfully';
  }

  @override
  String createFailedWithError(String error) {
    return 'Creation failed: $error';
  }

  @override
  String get noPlaylists => 'No playlists';

  @override
  String get noPlaylistsDescription =>
      'You haven\'t created or favorited any playlists yet';

  @override
  String get myPlaylists => 'My Playlists';

  @override
  String totalNItems(int count) {
    return '$count items total';
  }

  @override
  String get systemPlaylistCannotDelete => 'System playlists cannot be deleted';

  @override
  String get deletePlaylist => 'Delete Playlist';

  @override
  String get unfavoritePlaylist => 'Unfavorite Playlist';

  @override
  String get deletePlaylistConfirm =>
      'Deletion is irreversible. Users who favorited this playlist will lose access. Are you sure?';

  @override
  String unfavoritePlaylistConfirm(String name) {
    return 'Are you sure you want to unfavorite \"$name\"?';
  }

  @override
  String get unfavorite => 'Unfavorite';

  @override
  String get deleting => 'Deleting...';

  @override
  String get deleteSuccess => 'Deleted successfully';

  @override
  String get onlyOwnerCanEdit => 'Only the playlist owner can edit';

  @override
  String get editPlaylist => 'Edit Playlist';

  @override
  String get playlistNameRequired => 'Playlist name cannot be empty';

  @override
  String get privacyDescPrivate => 'Only you can view';

  @override
  String get privacyDescUnlisted => 'Only people with the link can view';

  @override
  String get privacyDescPublic => 'Anyone can view';

  @override
  String get addWorks => 'Add Works';

  @override
  String get addWorksInputHint =>
      'Enter text containing work IDs, RJ numbers will be auto-detected';

  @override
  String get workId => 'Work ID';

  @override
  String get workIdHint => 'e.g.: RJ123456\nrj233333';

  @override
  String detectedNWorkIds(int count) {
    return 'Detected $count work IDs';
  }

  @override
  String addNWorks(int count) {
    return 'Add $count';
  }

  @override
  String get noValidWorkIds => 'No valid work IDs found (starting with RJ)';

  @override
  String addingNWorks(int count) {
    return 'Adding $count works...';
  }

  @override
  String addedNWorksSuccess(int count) {
    return 'Successfully added $count works';
  }

  @override
  String get removeWork => 'Remove Work';

  @override
  String removeWorkConfirm(String title) {
    return 'Are you sure you want to remove \"$title\" from the playlist?';
  }

  @override
  String get removeSuccess => 'Removed successfully';

  @override
  String removeFailedWithError(String error) {
    return 'Remove failed: $error';
  }

  @override
  String get saving => 'Saving...';

  @override
  String get saveSuccess => 'Saved successfully';

  @override
  String saveFailedWithError(String error) {
    return 'Save failed: $error';
  }

  @override
  String get noWorks => 'No works';

  @override
  String get playlistNoWorksDescription =>
      'No works have been added to this playlist yet';

  @override
  String get lastUpdated => 'Last updated';

  @override
  String get createdTime => 'Created';

  @override
  String nWorksCount(int count) {
    return '$count works';
  }

  @override
  String nPlaysCount(int count) {
    return '$count plays';
  }

  @override
  String get removeFromPlaylist => 'Remove from playlist';

  @override
  String get checkNetworkOrRetry =>
      'Please check your network connection or try again later';

  @override
  String get reachedEnd => 'You\'ve reached the end~';

  @override
  String excludedNWorks(int count) {
    return 'Excluded $count works';
  }

  @override
  String pageExcludedNWorks(int count) {
    return 'This page excluded $count works';
  }

  @override
  String get noSubtitlesAvailable => 'No subtitles available';

  @override
  String get translateLyrics => 'Translate lyrics';

  @override
  String get fullscreenLyrics => 'Fullscreen lyrics';

  @override
  String get showOriginalLyrics => 'Show original';

  @override
  String get showTranslatedLyrics => 'Show translation';

  @override
  String get translatingLyrics => 'Translating...';

  @override
  String get lyricTranslationFailed => 'Lyric translation failed';

  @override
  String get lyricTranslationConfirmMessage =>
      'Translate the currently playing lyrics and show the result immediately. When automatic saving is enabled, the same-name .lrc file in the subtitle library will be overwritten. Switching tracks during translation discards the result.';

  @override
  String get unlock => 'Unlock';

  @override
  String get backToCover => 'Back to cover';

  @override
  String get lyricHintTapCover => 'Tap cover or title to enter subtitle view';

  @override
  String get floatingSubtitle => 'Floating Subtitle';

  @override
  String get playlistEmpty => 'Playlist is empty';

  @override
  String get gotIt => 'Got it';

  @override
  String nMinutes(int count) {
    return '$count min';
  }

  @override
  String nHours(int count) {
    return '$count hr';
  }

  @override
  String get titleLabel => 'Title';

  @override
  String get rjNumberLabel => 'RJ Number';

  @override
  String get workIdLabel => 'Work ID';

  @override
  String get tapToViewRatingDetail => 'Tap to view rating details';

  @override
  String priceInYen(int price) {
    return '$price Yen';
  }

  @override
  String soldCount(String count) {
    return 'Sold: $count';
  }

  @override
  String get circleAndVaSection => 'Circle | Voice Actors';

  @override
  String get subtitleBadge => 'Subtitle';

  @override
  String get otherEditions => 'Other Editions';

  @override
  String tenThousandSuffix(String count) {
    return '${count}k';
  }

  @override
  String get packingWork => 'Packing work...';

  @override
  String get workDirectoryNotExist => 'Work directory does not exist';

  @override
  String get packingFailed => 'Packing failed';

  @override
  String exportSuccess(String path) {
    return 'Export successful: $path';
  }

  @override
  String exportFailed(String error) {
    return 'Export failed: $error';
  }

  @override
  String get exportAsZip => 'Export as ZIP';

  @override
  String get offlineBadge => 'Offline';

  @override
  String loadFilesFailed(String error) {
    return 'Failed to load files: $error';
  }

  @override
  String get unknown => 'Unknown';

  @override
  String get noPlayableAudioFiles => 'No playable audio files found';

  @override
  String cannotFindAudioFile(String title) {
    return 'Cannot find audio file: $title';
  }

  @override
  String nowPlayingNOfTotal(String title, int current, int total) {
    return 'Now playing: $title ($current/$total)';
  }

  @override
  String get noAudioCannotLoadSubtitle =>
      'No audio playing, cannot load subtitle';

  @override
  String get loadSubtitle => 'Load Subtitle';

  @override
  String get loadSubtitleConfirm =>
      'Load this file as subtitle for the current audio?';

  @override
  String get subtitleFile => 'Subtitle file';

  @override
  String get currentAudio => 'Current audio';

  @override
  String get subtitleAutoRestoreNote =>
      'Subtitle will auto-restore to default matching when switching audio';

  @override
  String get confirmLoad => 'Confirm Load';

  @override
  String get loadingSubtitle => 'Loading subtitle...';

  @override
  String subtitleLoadSuccess(String title) {
    return 'Subtitle loaded: $title';
  }

  @override
  String subtitleLoadFailed(String error) {
    return 'Subtitle load failed: $error';
  }

  @override
  String get cannotPreviewImageMissingInfo =>
      'Cannot preview image: missing required info';

  @override
  String get cannotFindImageFile => 'Cannot find image file';

  @override
  String get cannotPreviewTextMissingInfo =>
      'Cannot preview text: missing required info';

  @override
  String get cannotPreviewPdfMissingInfo =>
      'Cannot preview PDF: missing required info';

  @override
  String get cannotPlayVideoMissingId => 'Cannot play video: missing file ID';

  @override
  String get cannotPlayVideoMissingParams =>
      'Cannot play video: missing required parameters';

  @override
  String get cannotPlayDirectly => 'Cannot play directly';

  @override
  String get noVideoPlayerFound =>
      'No supported video player found on this device.';

  @override
  String get youCan => 'You can:';

  @override
  String get copyLinkToExternalPlayer =>
      '1. Copy the link to an external player (e.g. MX Player, VLC)';

  @override
  String get openInBrowserOption => '2. Open in browser';

  @override
  String playVideoError(String error) {
    return 'Error playing video: $error';
  }

  @override
  String get noFiles => 'No files';

  @override
  String get resourceFiles => 'Resource Files';

  @override
  String resourceFilesTranslated(int count) {
    return 'Resource Files (translated $count items)';
  }

  @override
  String get translationOriginal => 'Orig';

  @override
  String get translationTranslated => 'Trans';

  @override
  String copiedName(String title) {
    return 'Copied name: $title';
  }

  @override
  String translationComplete(int count) {
    return 'Translation complete: $count items';
  }

  @override
  String get noContentToTranslate => 'No content to translate';

  @override
  String get preparingTranslation => 'Preparing translation...';

  @override
  String translatingProgress(int current, int total) {
    return 'Translating $current/$total';
  }

  @override
  String nItems(int count) {
    return '$count items';
  }

  @override
  String get loadAsSubtitle => 'Load as subtitle';

  @override
  String get preview => 'Preview';

  @override
  String openVideoFileError(String error) {
    return 'Error opening video file: $error';
  }

  @override
  String cannotOpenVideoFile(String message) {
    return 'Cannot open video file: $message';
  }

  @override
  String get noFileTreeInfo => 'No file tree information';

  @override
  String get workFolderNotExist => 'Work folder does not exist';

  @override
  String get cannotPlayAudioMissingId => 'Cannot play audio: missing file ID';

  @override
  String get audioFileNotExist => 'Audio file does not exist';

  @override
  String get noPreviewableImages => 'No previewable images found';

  @override
  String get cannotPreviewTextMissingId =>
      'Cannot preview text: missing file ID';

  @override
  String get cannotFindFilePath => 'Cannot find file path';

  @override
  String fileNotExist(String title) {
    return 'File does not exist: $title';
  }

  @override
  String get cannotPreviewPdfMissingId => 'Cannot preview PDF: missing file ID';

  @override
  String get videoFileNotExist => 'Video file does not exist';

  @override
  String get cannotOpenVideo => 'Cannot open video';

  @override
  String errorInfo(String message) {
    return 'Error: $message';
  }

  @override
  String get installVideoPlayerApp =>
      'Please install a video player app (e.g. VLC, MX Player)';

  @override
  String get filePathLabel => 'File path:';

  @override
  String get noDownloadedFiles => 'No downloaded files';

  @override
  String get offlineFiles => 'Offline Files';

  @override
  String unsupportedFileType(String title) {
    return 'This file type is not supported: $title';
  }

  @override
  String get deleteFilePrompt => 'Are you sure you want to delete this file?';

  @override
  String deletedItem(String title) {
    return 'Deleted: $title';
  }

  @override
  String get selectAtLeastOneFile => 'Please select at least one file';

  @override
  String addedNFilesToDownloadQueue(int count) {
    return 'Added $count files to download queue';
  }

  @override
  String downloadedAndSelected(int downloaded, int selected) {
    return 'Downloaded $downloaded · Selected $selected';
  }

  @override
  String downloadN(int count) {
    return 'Download ($count)';
  }

  @override
  String get checkingDownloadedFiles => 'Checking downloaded files...';

  @override
  String get noDownloadableFiles => 'No downloadable files';

  @override
  String get selectFilesToDownload => 'Select Files to Download';

  @override
  String downloadedNCount(int count) {
    return '$count downloaded';
  }

  @override
  String selectedNCount(int count) {
    return '$count selected';
  }

  @override
  String get pleaseEnterServerAddress => 'Please enter server address';

  @override
  String get pleaseEnterUsername => 'Please enter username';

  @override
  String get pleaseEnterPassword => 'Please enter password';

  @override
  String get notTestedYet => 'Not tested yet';

  @override
  String latencyResultDetail(String latency, String status) {
    return 'Latency $latency ($status)';
  }

  @override
  String connectionFailedWithDetail(String error) {
    return 'Connection failed: $error';
  }

  @override
  String get noAccountTapToRegister => 'No account? Tap to register';

  @override
  String get haveAccountTapToLogin => 'Have an account? Tap to login';

  @override
  String get cannotDeleteActiveAccount =>
      'Cannot delete the currently active account';

  @override
  String get selectAccount => 'Select Account';

  @override
  String get noSavedAccounts => 'No saved accounts';

  @override
  String get addAccountToGetStarted => 'Add an account to get started';

  @override
  String get unknownHost => 'Unknown host';

  @override
  String lastUsedTime(String time) {
    return 'Last used: $time';
  }

  @override
  String daysAgo(int count) {
    return '$count days ago';
  }

  @override
  String hoursAgo(int count) {
    return '$count hours ago';
  }

  @override
  String minutesAgo(int count) {
    return '$count minutes ago';
  }

  @override
  String get justNow => 'Just now';

  @override
  String get confirmDelete => 'Confirm Delete';

  @override
  String deleteSelectedConfirm(int count) {
    return 'Delete $count selected items?';
  }

  @override
  String deletedNOfTotalItems(int success, int total) {
    return 'Deleted $success/$total items';
  }

  @override
  String get importingSubtitleFile => 'Importing subtitle file...';

  @override
  String get preparingImport => 'Preparing import...';

  @override
  String get preparingExtract => 'Preparing to extract...';

  @override
  String get importSubtitleFile => 'Import Subtitle File';

  @override
  String get supportedSubtitleFormats =>
      'Supports .srt, .vtt, .lrc and other subtitle formats';

  @override
  String get importFolder => 'Import Folder';

  @override
  String get importFolderDesc =>
      'Preserves folder structure, imports only subtitle files';

  @override
  String get importArchive => 'Import Archive';

  @override
  String get importArchiveDesc =>
      'Supports password-free ZIP archives.\nFor batch import, compress them into one archive.';

  @override
  String get subtitleLibraryGuide => 'Subtitle Library Usage Guide';

  @override
  String get subtitleLibraryFunction => 'Subtitle Library Function';

  @override
  String get subtitleLibraryFunctionDesc =>
      'Stores imported/saved subtitle files, supports auto/manual loading during playback';

  @override
  String get subtitleAutoLoad => 'Subtitle Auto-load';

  @override
  String get subtitleAutoLoadDesc =>
      'When playing audio, the system automatically searches for matching subtitles:';

  @override
  String get smartCategoryAndMark => 'Smart Categorization & Marking';

  @override
  String get open => 'Open';

  @override
  String get moveTo => 'Move to';

  @override
  String get rename => 'Rename';

  @override
  String get newName => 'New name';

  @override
  String get renameSuccess => 'Rename successful';

  @override
  String get renameFailed => 'Rename failed';

  @override
  String deleteItemConfirm(String title) {
    return 'Delete \"$title\"?';
  }

  @override
  String get deleteFolderContentsWarning =>
      'This will delete all contents in the folder.';

  @override
  String get deleteFailed => 'Delete failed';

  @override
  String subtitleLoaded(String title) {
    return 'Subtitle loaded: $title';
  }

  @override
  String get moveSuccess => 'Move successful';

  @override
  String get moveFailed => 'Move failed';

  @override
  String previewFailed(String error) {
    return 'Preview failed: $error';
  }

  @override
  String openFailed(String error) {
    return 'Open failed: $error';
  }

  @override
  String get back => 'Back';

  @override
  String get subtitleLibraryEmpty => 'Subtitle library is empty';

  @override
  String get tapToImportSubtitle => 'Tap the + button to import subtitles';

  @override
  String get importSubtitle => 'Import Subtitle';

  @override
  String get sampleSubtitleContent => '♪ Sample subtitle content ♪';

  @override
  String get presetStyles => 'Preset Styles';

  @override
  String get backgroundOpacity => 'Background Opacity';

  @override
  String get colorSettings => 'Color Settings';

  @override
  String get shapeSettings => 'Shape Settings';

  @override
  String get cornerRadius => 'Corner Radius';

  @override
  String get horizontalPadding => 'Horizontal Padding';

  @override
  String get verticalPadding => 'Vertical Padding';

  @override
  String get resetStyle => 'Atur ulang gaya';

  @override
  String get resetStyleConfirm => 'Pulihkan gaya bawaan?';

  @override
  String get restoreDefaultStyle => 'Pulihkan gaya bawaan';

  @override
  String get reset => 'Atur ulang';

  @override
  String noBlockedItemsOfType(String type) {
    return 'No blocked $type';
  }

  @override
  String unblockedItem(String item) {
    return 'Unblocked: $item';
  }

  @override
  String addBlockedItem(String type) {
    return 'Add Blocked $type';
  }

  @override
  String blockedItemName(String type) {
    return '$type name';
  }

  @override
  String enterBlockedItemHint(String type) {
    return 'Enter $type to block';
  }

  @override
  String blockedItemAdded(String item) {
    return 'Blocked: $item';
  }

  @override
  String workCountLabel(int count) {
    return 'Works: $count';
  }

  @override
  String get miniPlayer => 'Pemutar mini';

  @override
  String get lineHeight => 'Tinggi baris';

  @override
  String get portraitPlayerBelowCover => 'Pemutar tegak (di bawah sampul)';

  @override
  String get fullscreenSubtitleMode => 'Subtitle layar penuh';

  @override
  String get activeSubtitleFontSize => 'Ukuran subtitle aktif';

  @override
  String get inactiveSubtitleFontSize => 'Ukuran subtitle lainnya';

  @override
  String get restoreDefaultSettings => 'Restore Default Settings';

  @override
  String get confirmRestoreDefaultSettings =>
      'Are you sure you want to restore the default settings?';

  @override
  String get guideInPrefix => 'In ';

  @override
  String get guideParsedFolder => '<Parsed>';

  @override
  String get guideFindWorkDesc =>
      ' folder, find matching works\nSupported folder format: RJ123456';

  @override
  String get guideSavedFolder => '<Saved>';

  @override
  String get guideFindSubtitleDesc => ' folder, find individual subtitle files';

  @override
  String get guideMatchRule =>
      'Matching rule: subtitle filename matches audio filename (with or without audio extension)';

  @override
  String get guideRecognizedWorkPrefix => 'Recognized works get a green ';

  @override
  String get guideTagSuffix => ' tag, and audio file icons get a ';

  @override
  String get guideSubtitleMatchSuffix =>
      ' mark, indicating subtitle library match';

  @override
  String get guideAutoRecognizeRJ =>
      'Auto-recognize RJ format on import, categorize to <Parsed>';

  @override
  String get guideAutoAddRJPrefix =>
      'Pure numeric folders auto-add RJ prefix (e.g. 123456 → RJ123456)';

  @override
  String get unknownFile => 'Unknown file';

  @override
  String deleteWithCount(int count) {
    return 'Delete ($count)';
  }

  @override
  String get searchSubtitles => 'Search subtitles...';

  @override
  String nFilesWithSize(int count, String size) {
    return '$count files • $size';
  }

  @override
  String get rootDirectory => 'Root';

  @override
  String get goToParent => 'Go to parent';

  @override
  String moveToTarget(String name) {
    return 'Move to: $name';
  }

  @override
  String get noSubfoldersHere => 'No subfolders in this directory';

  @override
  String addedToPlaylist(String name) {
    return 'Added to playlist \"$name\"';
  }

  @override
  String removedFromPlaylist(String name) {
    return 'Removed from playlist \"$name\"';
  }

  @override
  String get alreadyFavorited => 'Favorited';

  @override
  String loadImageFailedWithError(String error) {
    return 'Failed to load image\n$error';
  }

  @override
  String get noImageAvailable => 'No image available';

  @override
  String get storagePermissionRequiredForImage =>
      'Storage permission required to save images';

  @override
  String get savedToGallery => 'Saved to gallery';

  @override
  String get saveCoverImage => 'Save Cover Image';

  @override
  String savedToPath(String path) {
    return 'Saved to: $path';
  }

  @override
  String get doubleTapToZoom => 'Double-tap to zoom · Pinch to scale';

  @override
  String getStatusFailed(String error) {
    return 'Failed to get status: $error';
  }

  @override
  String get deleteRecord => 'Delete Record';

  @override
  String deletePlayRecordConfirm(String title) {
    return 'Are you sure you want to delete the play record for \"$title\"?';
  }

  @override
  String get notPlayedYet => 'Not played yet';

  @override
  String playbackFailed(String error) {
    return 'Playback failed: $error';
  }

  @override
  String get storagePermissionRequired => 'Storage Permission Required';

  @override
  String get storagePermissionForGalleryDesc =>
      'Permission to access the photo gallery is required to save images. Please grant permission in settings.';

  @override
  String get goToSettings => 'Go to Settings';

  @override
  String get imageSavedToGallery => 'Image saved to gallery';

  @override
  String imageSavedToPath(String path) {
    return 'Image saved to: $path';
  }

  @override
  String get pullDownForNextPage => 'Pull down to go to next page';

  @override
  String get releaseForNextPage => 'Release to go to next page';

  @override
  String get jumpTo => 'Jump';

  @override
  String get goToPageTitle => 'Go to Page';

  @override
  String pageNumberRange(int max) {
    return 'Page (1-$max)';
  }

  @override
  String get enterPageNumber => 'Enter page number';

  @override
  String enterValidPageNumber(int max) {
    return 'Please enter a valid page number (1-$max)';
  }

  @override
  String get previousPage => 'Previous';

  @override
  String get nextPage => 'Next';

  @override
  String get localPdfNotExist => 'Local PDF file does not exist';

  @override
  String get cannotOpenPdf => 'Cannot open PDF file';

  @override
  String loadPdfFailed(String error) {
    return 'Failed to load PDF: $error';
  }

  @override
  String pdfPageOfTotal(int current, int total) {
    return 'Page $current of $total';
  }

  @override
  String get loadingPdf => 'Loading PDF...';

  @override
  String get pdfPathInvalid => 'PDF file path is invalid';

  @override
  String get desktopPdfPreviewNotSupported =>
      'Desktop PDF preview is not yet supported';

  @override
  String get openWithSystemApp => 'Open with system default app';

  @override
  String renderPdfFailed(String error) {
    return 'PDF rendering failed: $error';
  }

  @override
  String get ratingDetails => 'Rating Details';

  @override
  String get selectSaveDirectory => 'Select Save Directory';

  @override
  String get noSubtitleContentToSave => 'No subtitle content to save';

  @override
  String get savedToSubtitleLibrary => 'Saved to subtitle library';

  @override
  String get translatedLyricsNotSaved =>
      'Translation complete; shown only during current playback.';

  @override
  String get saveToLocal => 'Save to Local';

  @override
  String get selectDirectoryToSaveFile => 'Select directory to save file';

  @override
  String get saveToSubtitleLibrary => 'Save to Subtitle Library';

  @override
  String get saveToSubtitleLibraryDesc =>
      'Save to the \"Saved\" folder in subtitle library';

  @override
  String get saveToFile => 'Save to file';

  @override
  String get noContentToSave => 'No content to save';

  @override
  String fileSavedToPath(String path) {
    return 'File saved to: $path';
  }

  @override
  String get localFileNotExist =>
      'Local file does not exist, please try reloading';

  @override
  String loadTextFailed(String error) {
    return 'Failed to load text: $error';
  }

  @override
  String get previewMode => 'Preview Mode';

  @override
  String get editMode => 'Edit Mode';

  @override
  String get showOriginal => 'Show Original';

  @override
  String get translateContent => 'Translate Content';

  @override
  String get editTextContentHint => 'Edit text content...';

  @override
  String get markButton => 'Mark';

  @override
  String get bookmarkRemoved => 'Bookmark removed';

  @override
  String setProgressAndRating(String progress, int rating) {
    return 'Set to: $progress, rating: $rating stars';
  }

  @override
  String setProgressTo(String progress) {
    return 'Set to: $progress';
  }

  @override
  String ratingSetTo(int rating) {
    return 'Rating set to: $rating stars';
  }

  @override
  String get updated => 'Updated';

  @override
  String addTagFailed(String error) {
    return 'Failed to add tag: $error';
  }

  @override
  String addWithCount(int count) {
    return 'Add ($count)';
  }

  @override
  String get undo => 'Undo';

  @override
  String nStars(int count) {
    return '$count stars';
  }

  @override
  String get voteRemoved => 'Vote removed';

  @override
  String get votedUp => 'Voted up';

  @override
  String get votedDown => 'Voted down';

  @override
  String voteFailedWithError(String error) {
    return 'Vote failed: $error';
  }

  @override
  String get voteFor => 'Support';

  @override
  String get voteAgainst => 'Against';

  @override
  String get voted => 'Voted';

  @override
  String tagBlockedWithName(String name) {
    return 'Tag blocked: $name';
  }

  @override
  String get subtitleParseFailedUnsupportedFormat =>
      'Parse failed, unsupported format';

  @override
  String get lyricPresetDynamic => 'Dynamic';

  @override
  String get lyricPresetClassic => 'Classic';

  @override
  String get lyricPresetModern => 'Modern';

  @override
  String get lyricPresetMinimal => 'Minimal';

  @override
  String get lyricPresetVibrant => 'Vibrant';

  @override
  String get lyricPresetElegant => 'Elegant';

  @override
  String get lyricPresetDynamicDesc => 'Follows system theme, auto color';

  @override
  String get lyricPresetClassicDesc => 'Black background, white text, classic';

  @override
  String get lyricPresetModernDesc => 'Gradient background, stylish modern';

  @override
  String get lyricPresetMinimalDesc => 'Light transparent, simple and elegant';

  @override
  String get lyricPresetVibrantDesc => 'Vivid colors, full of energy';

  @override
  String get lyricPresetElegantDesc => 'Deep blue, refined elegance';

  @override
  String get floatingLyricLoading => '♪ Loading subtitle ♪';

  @override
  String get subtitleFileNotExist => 'File does not exist';

  @override
  String get subtitleMissingInfo => 'Missing required info';

  @override
  String get privacyDefaultTitle => 'Playing Audio';

  @override
  String get offlineModeStartup =>
      'Network connection failed, starting in offline mode';

  @override
  String get playlistInfoNotLoaded => 'Playlist info not loaded';

  @override
  String get encodingUnrecognized =>
      'File encoding unrecognized, cannot display content correctly';

  @override
  String editPlaylistFailed(String error) {
    return 'Failed to edit playlist: $error';
  }

  @override
  String unsupportedFileTypeWithTitle(String title) {
    return 'Cannot open this file type: $title';
  }

  @override
  String get settingsSaved => 'Settings saved';

  @override
  String get restoredToDefault => 'Restored to default settings';

  @override
  String get restoreDefault => 'Restore Default';

  @override
  String get saveSettings => 'Save Settings';

  @override
  String get addAtLeastOneSearchCondition =>
      'Please add at least one search condition';

  @override
  String get privacyModeSettingsTitle => 'Privacy Mode Settings';

  @override
  String get whatIsPrivacyMode => 'What is Privacy Mode?';

  @override
  String get privacyModeDescription =>
      'When enabled, playback information displayed in system notifications, lock screen, etc. will be blurred to protect your privacy.';

  @override
  String get enablePrivacyMode => 'Enable Privacy Mode';

  @override
  String get privacyModeEnabledSubtitle =>
      'Enabled - Playback info will be hidden';

  @override
  String get privacyModeDisabledSubtitle =>
      'Disabled - Playback info displayed normally';

  @override
  String get blurOptions => 'Blur Options';

  @override
  String get blurNotificationCover => 'Blur Notification Cover';

  @override
  String get blurNotificationCoverSubtitle =>
      'Apply blur to cover art in system notifications, lock screen, or control center';

  @override
  String get blurInAppCover => 'Blur In-App Cover';

  @override
  String get blurInAppCoverSubtitle =>
      'Blur cover art in player, lists, and other screens';

  @override
  String get replaceTitle => 'Replace Title';

  @override
  String get replaceTitleSubtitle => 'Replace real title with a custom title';

  @override
  String get replaceTitleContent => 'Replacement Title Content';

  @override
  String get setReplaceTitle => 'Set Replacement Title';

  @override
  String get enterDisplayTitle => 'Enter the title to display';

  @override
  String get replaceTitleSaved => 'Replacement title saved';

  @override
  String get effectExample => 'Example';

  @override
  String get downloadPathSettings => 'Download Path Settings';

  @override
  String loadPathFailedWithError(String error) {
    return 'Failed to load path: $error';
  }

  @override
  String get platformNotSupportCustomPath =>
      'Custom download path is not supported on this platform';

  @override
  String activeDownloadsWarning(int count) {
    return '$count download tasks are in progress. Please cancel or complete them before switching paths';
  }

  @override
  String setPathFailedWithError(String error) {
    return 'Failed to set path: $error';
  }

  @override
  String get confirmMigrateFiles => 'Confirm File Migration';

  @override
  String get migrateFilesToNewDir =>
      'Existing downloaded files will be migrated to the new directory:';

  @override
  String get migrationMayTakeTime =>
      'This operation may take some time depending on the number and size of files.';

  @override
  String get confirmMigrate => 'Confirm Migration';

  @override
  String get restoreDefaultPath => 'Restore Default Path';

  @override
  String get restoreDefaultPathConfirm =>
      'Restore download path to default location and migrate all files.\n\nContinue?';

  @override
  String get defaultPathRestored => 'Default path restored';

  @override
  String resetPathFailedWithError(String error) {
    return 'Failed to restore default path: $error';
  }

  @override
  String get migratingFiles => 'Migrating files...';

  @override
  String get doNotCloseApp => 'Please do not close the app';

  @override
  String get currentDownloadPath => 'Current Download Path';

  @override
  String get customPath => 'Custom Path';

  @override
  String get defaultPath => 'Default Path';

  @override
  String get changeCustomPath => 'Change Custom Path';

  @override
  String get setCustomPath => 'Set Custom Path';

  @override
  String get usageInstructions => 'Usage Instructions';

  @override
  String get downloadPathUsageDesc =>
      '• After customizing the path, all existing files will be automatically migrated\n• Do not close the app during migration\n• Choose a directory with sufficient storage space\n• When restoring the default path, files will be migrated back automatically';

  @override
  String get llmTranslationSettings => 'Penyedia LLM';

  @override
  String get apiEndpointUrl => 'API Endpoint URL';

  @override
  String get apiBaseUrl => 'API Base URL';

  @override
  String get apiProtocol => 'API Protocol';

  @override
  String get chatCompletionsProtocol => 'Chat Completions (/chat/completions)';

  @override
  String get responsesProtocol => 'Responses (/responses)';

  @override
  String get anthropicProtocol => 'Anthropic Messages (/messages)';

  @override
  String get openaiCompatibleEndpoint =>
      'The selected protocol suffix is added automatically';

  @override
  String get pleaseEnterApiUrl => 'Please enter API endpoint URL';

  @override
  String get pleaseEnterValidUrl => 'Please enter a valid URL';

  @override
  String get pleaseEnterApiKey => 'Please enter API Key';

  @override
  String get modelName => 'Model Name';

  @override
  String get pleaseEnterModelName => 'Please enter model name';

  @override
  String get concurrencyCount => 'Concurrency';

  @override
  String get concurrencyDescription =>
      'Number of concurrent translation requests, recommended 3-5';

  @override
  String get promptSection => 'Prompt';

  @override
  String get promptDescription =>
      'Since the system uses chunked translation, please ensure the prompt clearly instructs to output only translation results without any explanation.';

  @override
  String get enterSystemPrompt => 'Enter system prompt...';

  @override
  String get pleaseEnterPrompt => 'Please enter a prompt';

  @override
  String get restoreDefaultPrompt => 'Restore Default Prompt';

  @override
  String get confirmRestoreButtonOrder =>
      'Are you sure you want to restore the default button order?';

  @override
  String get buttonDisplayRules => 'Button Display Rules';

  @override
  String buttonDisplayRulesDesc(int maxVisible) {
    return '• The first $maxVisible buttons will be shown at the bottom of the player\n• The remaining buttons will be in the \"More\" menu';
  }

  @override
  String get shownInPlayer => 'Shown in player';

  @override
  String get shownInMoreMenu => 'Shown in More menu';

  @override
  String get audioFormatPriority => 'Audio Format Priority';

  @override
  String get confirmRestoreAudioFormat =>
      'Are you sure you want to restore the default audio format priority?';

  @override
  String get priorityDescription => 'Priority Description';

  @override
  String get audioFormatPriorityDesc =>
      '• When opening a work\'s detail page, the folder with the highest priority audio format will be expanded first';

  @override
  String get ratingInfo => 'Rating Info';

  @override
  String get showRatingAndReviewCount => 'Show work rating and review count';

  @override
  String get priceInfo => 'Price Info';

  @override
  String get showWorkPrice => 'Show work price';

  @override
  String get durationInfo => 'Duration Info';

  @override
  String get showWorkDuration => 'Show work duration';

  @override
  String get showWorkTotalDuration => 'Show total work duration';

  @override
  String get salesInfo => 'Sales Info';

  @override
  String get showWorkSalesCount => 'Show work sales count';

  @override
  String get externalLinkInfo => 'External Links';

  @override
  String get showExternalLinks =>
      'Show external links such as DLsite, official website, etc.';

  @override
  String get releaseDateInfo => 'Release Date';

  @override
  String get showWorkReleaseDate => 'Show work release date';

  @override
  String get translateButtonLabel => 'Translate Button';

  @override
  String get showTranslateButton => 'Show translate button for work title';

  @override
  String get subtitleTagLabel => 'Subtitle Tag';

  @override
  String get showSubtitleTagOnCover => 'Show subtitle tag on cover image';

  @override
  String get showAgeRatingOnDetail => 'Show age rating on work detail page';

  @override
  String get recommendationsLabel => 'Related Recommendations';

  @override
  String get showRecommendations =>
      'Show related recommendations on work detail page';

  @override
  String get circleInfo => 'Circle Info';

  @override
  String get showWorkCircle => 'Show work\'s circle';

  @override
  String get workCardSizeSubtitle =>
      'Adjust grid density to make covers larger or keep the current size';

  @override
  String get workCardFontSize => 'Card Text Size';

  @override
  String get workCardFontSizeSubtitle =>
      'Adjust title and metadata text on work cards';

  @override
  String get cardSizeNormal => 'Normal';

  @override
  String get cardSizeLarge => 'Large';

  @override
  String get cardSizeExtraLarge => 'XL';

  @override
  String get fontSizeNormal => 'Normal';

  @override
  String get fontSizeLarge => 'Large';

  @override
  String get fontSizeExtraLarge => 'XL';

  @override
  String get showSubtitleTagOnCard => 'Show subtitle tag on work card';

  @override
  String get showAgeRatingOnCard => 'Show age rating on work card';

  @override
  String get myTabsDisplaySettings => 'Tab Koleksi ASMR.one';

  @override
  String get showOnlineMarks => 'Tampilkan karya yang ditandai secara online';

  @override
  String get cannotBeDisabled => 'Selalu ditampilkan';

  @override
  String get showPlaylists => 'Tampilkan daftar putar yang dibuat';

  @override
  String get showSubtitleLibrary => 'Tampilkan perpustakaan subtitle';

  @override
  String get playlistPrivacyPrivateDesc => 'Only you can view';

  @override
  String get playlistPrivacyUnlistedDesc =>
      'Only people with the link can view';

  @override
  String get playlistPrivacyPublicDesc => 'Anyone can view';

  @override
  String get clearTranslationCache => 'Bersihkan cache terjemahan';

  @override
  String get translationCacheCleared => 'Cache terjemahan dibersihkan';

  @override
  String get platformHintAndroid =>
      'Android: System file picker will be used, storage permission may be required';

  @override
  String get platformHintIOS =>
      'iOS: Due to system restrictions, the default path is used. Files can be accessed via the system file manager';

  @override
  String get platformHintWindows =>
      'Windows: Any accessible directory can be selected';

  @override
  String get platformHintMacOS =>
      'macOS: Any accessible directory can be selected';

  @override
  String get platformHintLinux =>
      'Linux: Any accessible directory can be selected';

  @override
  String get platformHintDefault =>
      'Select a directory to save downloaded files';

  @override
  String get subtitleFolderParsed => 'Parsed';

  @override
  String get subtitleFolderSaved => 'Saved';

  @override
  String get subtitleFolderUnknown => 'Unknown Works';

  @override
  String get sortDownloadDate => 'Download Date';

  @override
  String get sortWorkId => 'ID';

  @override
  String get searchDownloads => 'Search downloaded works...';

  @override
  String get logTitle => 'Log Aplikasi';

  @override
  String get logSubtitle => 'View and export app logs';

  @override
  String get logSearchHint => 'Cari log';

  @override
  String get logFilterAll => 'Semua';

  @override
  String get logCopy => 'Salin log';

  @override
  String get logExport => 'Ekspor berkas log';

  @override
  String get logClear => 'Bersihkan log';

  @override
  String get logCopied => 'Logs copied to clipboard';

  @override
  String logExported(String path) {
    return 'Logs exported to $path';
  }

  @override
  String logCount(int count) {
    return '$count entri';
  }

  @override
  String get logAutoScroll => 'Gulir otomatis';

  @override
  String get logEmpty => 'Belum ada log';

  @override
  String get proxySettingsOptional => 'Proxy';

  @override
  String get loginAdvancedSettings => 'Advanced settings';

  @override
  String proxyEnabled(String address) {
    return 'Enabled: $address';
  }

  @override
  String get proxyAddressNotSet => 'Not set (direct connection)';

  @override
  String get proxyHttpDescription => 'Connect through an HTTP proxy';

  @override
  String get useProxy => 'Use proxy';

  @override
  String get proxyAddress => 'Alamat proxy';

  @override
  String get proxyAddressFormat => 'Format: host:port, misalnya 127.0.0.1:7890';

  @override
  String get applyProxyAddress => 'Apply proxy address';

  @override
  String get invalidProxyAddress =>
      'Masukkan alamat dan port proxy HTTP yang valid';

  @override
  String get proxyModeDirect => 'Langsung';

  @override
  String get proxyModeSystem => 'Proxy sistem';

  @override
  String get proxyModeManual => 'Proxy manual';

  @override
  String get proxyModeDirectDescription => 'Hubungkan tanpa proxy';

  @override
  String get proxyModeSystemDescription => 'Ikuti pengaturan proxy perangkat';

  @override
  String get proxyModeManualDescription => 'Gunakan proxy HTTP di bawah ini';

  @override
  String get playlistDisplayFormat => 'Playlist layout';

  @override
  String get playlistDisplayFormatMasonry => 'Masonry';

  @override
  String get playlistDisplayFormatList => 'List';
}
