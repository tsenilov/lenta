<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Riwayat papan klip dalam jangkauan</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <strong>Bahasa Indonesia</strong> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Tautan kemarin, kalimat yang ingin Anda kutip, atau gambar untuk pesan berikutnya. Lenta menampilkan teks, tautan, gambar, dan PDF yang Anda salin sebagai deretan kartu di bagian bawah layar.

Pilih <strong>Mulai merekam</strong> lalu salin sesuatu. Buka panel dengan <kbd>⌃⌘V</kbd>. Tekan spasi untuk melihat pratinjau atau <kbd>⌘1–9</kbd> untuk menempelkan salah satu dari sembilan kartu pertama. Tanpa izin aksesibilitas, tekan <kbd>⌘V</kbd> untuk menyelesaikannya.

[![Lenta · Riwayat papan klip dalam jangkauan](../media/guides/id.png)](../media/guides/id.png)

[Mode gelap](../media/en/panel-dark.png) · [Panel ringkas](../media/en/panel-compact.png) · [Pengaturan](../media/en/settings.png) · [Video (EN)](../media/en/lenta-screencast.mp4) · [Video (RU)](../media/ru/lenta-screencast.mp4)

## Tautan dari tujuh hari terakhir

Pilih jenis tautan dan rentang tujuh hari terakhir. Simpan filter sebagai **koleksi cerdas**. Isinya diperbarui setiap hari. Anda bisa melihat jumlah hasil dan mencari di dalam koleksi tanpa mengubah aturan tersimpan.

Bandingkan tema melalui pratinjau. Saat pertama kali dibuka dari folder Aplikasi, Lenta akan diatur agar otomatis berjalan saat Anda masuk. Anda dapat menonaktifkannya di tiap Mac.

## Privasi

Jeda perekaman atau kecualikan aplikasi asal melalui menu kartu agar salinan berikutnya dari aplikasi itu tidak direkam. Awalnya, tidak ada aplikasi yang dikecualikan. Riwayat lokal terenkripsi dan dapat digunakan tanpa akun. Jika Anda mengaktifkan sinkronisasi terenkripsi antar-Mac, kata pencarian dalam aturan tersimpan juga ikut disinkronkan. Pada versi resmi yang ditandatangani, buka pengaturan sinkronisasi, pilih **Login dengan Google**, lalu izinkan akses di browser. Koneksi yang sudah memiliki otorisasi valid tetap berfungsi. Jika opsi masuk tidak tersedia pada versi yang Anda kompilasi sendiri, unduh versi resmi di bawah ini.

Dalam setiap folder Google Drive yang dipilih secara manual, cocokkan kode pemasangan dan setujui pertukaran kunci di kedua Mac. Versi lama dapat memberikan kunci secara otomatis. Pratinjau berasal dari versi 0.5.30. Folder bersama juga memerlukan konfirmasi kepercayaan. Pertukaran berlangsung otomatis di penyimpanan tersembunyi bawaan.

## [Unduh Lenta untuk macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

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
