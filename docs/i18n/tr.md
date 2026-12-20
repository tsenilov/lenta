<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Pano geçmişiniz elinizin altında</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <strong>Türkçe</strong> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Dün kopyaladığınız bağlantı, alıntı yapmak istediğiniz bir cümle ya da sonraki mesajınıza ekleyeceğiniz bir fotoğraf. Lenta, kopyaladığınız metinleri, bağlantıları, görselleri ve PDF’leri ekranın altında kartlar hâlinde gösterir.

<strong>Kaydı başlat</strong> seçeneğini belirleyip bir şey kopyalayın. Paneli <kbd>⌃⌘V</kbd> ile açın. Önizleme için boşluk tuşuna, ilk dokuz karttan birini yapıştırmak için <kbd>⌘1–9</kbd> tuşlarına basın. Erişilebilirlik izni vermediyseniz son adımda <kbd>⌘V</kbd> ile yapıştırın.

[![Lenta · Pano geçmişiniz elinizin altında](../media/guides/tr.png)](../media/guides/tr.png)

[Koyu mod](../media/en/panel-dark.png) · [Kompakt panel](../media/en/panel-compact.png) · [Ayarlar](../media/en/settings.png) · [Video (EN)](../media/en/lenta-screencast.mp4) · [Video (RU)](../media/ru/lenta-screencast.mp4)

## Son yedi günün bağlantıları

Tür olarak bağlantıları, tarih aralığı olarak son yedi günü seçin. Filtreleri **akıllı koleksiyon** olarak kaydedin. Liste her gün yenilenir. Eşleşme sayısını görebilir ve kayıtlı kuralları değiştirmeden koleksiyon içinde arama yapabilirsiniz.

Temaları önizlemede karşılaştırın. Lenta’yı Uygulamalar klasöründen ilk kez açtığınızda oturum açarken otomatik başlatma etkinleşir. Bu ayarı her Mac’te ayrı ayrı kapatabilirsiniz.

## Gizlilik

Kaydı duraklatabilir veya kart menüsünden kaynak uygulamayı hariç tutarak bundan sonraki kopyaların kaydedilmesini önleyebilirsiniz. Başlangıçta hiçbir uygulama hariç tutulmaz. Yerel geçmiş şifrelidir ve hesap gerektirmez. Mac’leriniz arasında şifreli eşzamanlamayı açarsanız kayıtlı kurallardaki arama terimleri de eşzamanlanır. İmzalı resmî sürümde eşzamanlama ayarlarını açın, **Google ile oturum aç** seçeneğini belirleyin ve tarayıcıda erişim izni verin. Yetkisi hâlâ geçerli olan mevcut bağlantılar çalışmaya devam eder. Yerel derlemede oturum açma kullanılamıyorsa aşağıdaki resmî sürümü indirin.

Elle seçilen tüm Google Drive klasörlerinde eşleştirme kodlarını karşılaştır ve her iki Mac’te anahtar alışverişini onayla. Eski sürümler anahtarları otomatik olarak verebilir. Önizlemeler 0.5.30 sürümüne aittir. Paylaşılan klasörler için ayrıca güven onayı gerekir. Varsayılan gizli depolamada anahtar alışverişi otomatiktir.

## [macOS için Lenta’yı indir](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

ZIP dosyasını açın ve `Lenta.app` dosyasını Uygulamalar klasörüne taşıyın. macOS uygulamanın açılmasını engellerse korumayı açık tutun ve uygulamayı kaynak koddan derleyin.

Lenta, GitHub’daki yeni sürümleri erişim belirteci olmadan otomatik olarak denetler. Yüklemek için **Güncelle** düğmesine tıklayın.

**Ayarlar → Güncellemeler** · Güncellemeleri kontrol et · Otomatik kontrol et

## Kaynak koddan kurulum

Apple Silicon işlemcili, Xcode ve Python 3 yüklü bir Mac’te ayrı bir grafik oturumu açın ve proje kök dizininde şu komutu çalıştırın.

```sh
bash scripts/build-app.sh
```

`dist/Lenta.app` dosyasını `/Applications` klasörüne taşıyıp uygulamayı açın.

[Kılavuz (EN)](../USER-GUIDE.md) · [Kılavuz (RU)](../USER-GUIDE.ru.md) · [Kaynak koddan kurulum (EN)](../../CONTRIBUTING.md#build-and-test) · [Gizlilik (EN)](../../PRIVACY.md) · [Güvenlik (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
