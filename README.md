<div align="center">
  <img src="assets/icons/app_icon_opaque.png" alt="Hiraukan" width="120" height="120">

# Hiraukan

**Bahasa Indonesia** | [English](README_EN.md) | [日本語](README_JA.md)

Hiraukan adalah aplikasi Android mandiri untuk menjelajahi, mendengarkan, dan mengunduh karya ASMR dari berbagai sumber.

[![Unduh rilis stable terbaru](https://img.shields.io/badge/Unduh-Stable%20terbaru-16744A?style=for-the-badge&logo=android&logoColor=white)](https://github.com/Noirero/Iraukan/releases/latest)

[![Flutter](https://img.shields.io/badge/Flutter-3.44.7-02569B?logo=flutter)](https://flutter.dev)
![Platform](https://img.shields.io/badge/Platform-Android%20arm64-lightgrey)
[![Lisensi](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

</div>

**Persyaratan:** perangkat Android arm64 (`arm64-v8a`). Di bagian **Assets** pada halaman rilis, unduh berkas `.apk` untuk memasang Hiraukan.

## Fitur utama

- **Enam ekstensi sumber:** ASMR.one, HentaiASMR, JapaneseASMR, ASMR+18, EroVoice, dan ASMR Hentai.
- **Jelajah:** pilih sumber lalu saring karya dengan **Semua**, **SFW**, atau **NSFW**.
- **Detail karya:** buka **Resource Files** untuk melihat berkas, lalu gunakan **Favorit**, **Mark**, atau **Koleksi** untuk menata karya.
- **Library Lokal:** unduh karya dan dengarkan secara offline.
- **VPN Iraukan:** gunakan konfigurasi WireGuard milik sendiri.

## Pindah dari Beta ke Stable

**Hiraukan** adalah versi stabil. **Hiraukan Beta** menyediakan versi prarilis untuk pengujian. Keduanya bisa dipasang berdampingan dan menyimpan data secara terpisah.

1. Pasang Stable tanpa menghapus Beta. Pastikan kedua aplikasi memiliki menu **Pengaturan → Koleksi & Data → Migrasi data Hiraukan**.
2. Di Beta, pilih **Bawa file unduhan** atau **Metadata saja**, lalu **Ekspor ke folder** di penyimpanan internal utama.
3. Di Stable, cadangkan dulu data yang sudah ada. Pilih **Impor paket migrasi**, buka berkas `.hiraukan` yang sudah selesai diekspor, lalu periksa konflik sebelum mengganti data.
4. Periksa koleksi, posisi dengar, dan unduhan yang dipindahkan sebelum menghapus Beta. Simpan paket migrasi secara privat karena isinya tidak terenkripsi.

**Batas backup Android:** aturan pencadangan otomatis dan transfer antarperangkat hanya mengizinkan indeks subtitle (`subtitle_library.db`) dan daftar ID ekstensi terpasang (`settings.hive`). Akun, hash PIN, cookie, token, riwayat, unduhan, dan konfigurasi VPN tidak ikut. Lihat [panduan migrasi Android](docs/ANDROID_DISTRIBUTION.md) untuk rincian.

## Kredit dan lisensi

Hiraukan dikembangkan dari [KikoFlu / Kikoeru-Flutter](https://github.com/Meteor-Sage/Kikoeru-Flutter) karya Meteor-Sage. Terima kasih kepada para kontributor KikoFlu dan Kikoeru.

Hiraukan didistribusikan dengan lisensi [GNU GPLv3](LICENSE).
