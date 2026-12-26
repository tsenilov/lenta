<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Semua bahasa</a></p>
<p align="center"><strong>Riwayat papan klip dalam jangkauan</strong><br>macOS 14+ · 0.5.44 (64) · GPLv3</p>

Tautan kemarin, kalimat yang ingin Anda kutip, atau gambar untuk pesan berikutnya. Lenta menampilkan teks, tautan, gambar, dan PDF yang Anda salin sebagai deretan kartu di bagian bawah layar.

Pilih <strong>Mulai merekam</strong> lalu salin sesuatu. Buka panel dengan <kbd>⌃⌘V</kbd>. Tekan spasi untuk melihat pratinjau atau <kbd>⌘1–9</kbd> untuk menempelkan salah satu dari sembilan kartu pertama. Di macOS 27.3 atau lebih baru, pilih aplikasi tujuan yang diizinkan untuk penempelan otomatis di pengaturan Lenta. Tanpa izin, tekan <kbd>⌘V</kbd> untuk menyelesaikannya.

[![Lenta · Riwayat papan klip dalam jangkauan](../media/guides/id.png)](../media/guides/id.png)

[Mode gelap](../media/en/panel-dark.png) · [Panel ringkas](../media/en/panel-compact.png) · [Pengaturan](../media/en/settings.png) · [Video (EN)](https://tsenilov.github.io/lenta/#demo) · [Video (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## Tautan dari tujuh hari terakhir

Pilih jenis tautan dan rentang tujuh hari terakhir. Simpan filter sebagai **koleksi cerdas**. Isinya diperbarui setiap hari. Anda bisa melihat jumlah hasil dan mencari di dalam koleksi tanpa mengubah aturan tersimpan.

Bandingkan tema melalui pratinjau. Saat pertama kali dibuka dari folder Aplikasi, Lenta akan diatur agar otomatis berjalan saat Anda masuk. Anda dapat menonaktifkannya di tiap Mac.

## Privasi

Jeda perekaman atau kecualikan aplikasi asal melalui menu kartu agar salinan berikutnya dari aplikasi itu tidak direkam. Awalnya, tidak ada aplikasi yang dikecualikan. Riwayat lokal terenkripsi dan dapat digunakan tanpa akun. Jika Anda mengaktifkan sinkronisasi terenkripsi antar-Mac, kata pencarian dalam aturan tersimpan juga ikut disinkronkan. Pada versi resmi yang ditandatangani, buka pengaturan sinkronisasi, pilih **Login dengan Google**, lalu izinkan akses di browser. Koneksi yang sudah memiliki otorisasi valid tetap berfungsi. Jika opsi masuk tidak tersedia pada versi yang Anda kompilasi sendiri, unduh versi resmi di bawah ini.

Dalam setiap folder Google Drive yang dipilih secara manual, cocokkan kode pemasangan dan setujui pertukaran kunci di kedua Mac. Versi lama dapat memberikan kunci secara otomatis. Pratinjau berasal dari versi 0.5.34. Folder bersama juga memerlukan konfirmasi kepercayaan. Pertukaran berlangsung otomatis di penyimpanan tersembunyi bawaan.

## [Unduh Lenta untuk macOS](https://github.com/tsenilov/lenta/releases/latest)

Unduh ZIP dan `SHA256SUMS` dari rilis yang sama. Jalankan `shasum -a 256 -c SHA256SUMS` di Terminal dalam folder yang berisi kedua file. Lanjutkan hanya jika hasilnya `OK`.

Ekstrak ZIP dan pindahkan `Lenta.app` ke folder Aplikasi. Jika macOS memblokir aplikasi, biarkan perlindungan tetap aktif dan kompilasi aplikasi dari kode sumber.

Lenta otomatis memeriksa versi baru di GitHub tanpa token. Pilih **Perbarui** untuk menginstalnya.

**Pengaturan → Pembaruan** · Periksa pembaruan · Periksa secara otomatis

## Instalasi dari kode sumber

Di Mac dengan Apple Silicon, Xcode, dan Python 3, buka sesi grafis terpisah lalu jalankan perintah ini dari direktori utama proyek.

```sh
bash scripts/build-app.sh
```

Pindahkan `dist/Lenta.app` ke `/Applications` lalu buka aplikasi.

[Panduan (EN)](../USER-GUIDE.md) · [Panduan (RU)](../USER-GUIDE.ru.md) · [Instalasi dari kode sumber (EN)](../../CONTRIBUTING.md#build-and-test) · [Privasi (EN)](../../PRIVACY.md) · [Keamanan (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
