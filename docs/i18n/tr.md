<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Tüm diller</a></p>
<p align="center"><strong>Pano geçmişiniz elinizin altında</strong><br>macOS 14+ · 0.5.44 (64) · GPLv3</p>

Dün kopyaladığınız bağlantı, alıntı yapmak istediğiniz bir cümle ya da sonraki mesajınıza ekleyeceğiniz bir fotoğraf. Lenta, kopyaladığınız metinleri, bağlantıları, görselleri ve PDF’leri ekranın altında kartlar hâlinde gösterir.

<strong>Kaydı başlat</strong> seçeneğini belirleyip bir şey kopyalayın. Paneli <kbd>⌃⌘V</kbd> ile açın. Önizleme için boşluk tuşuna, ilk dokuz karttan birini yapıştırmak için <kbd>⌘1–9</kbd> tuşlarına basın. macOS 27.3 ve sonrasında Lenta ayarlarında otomatik yapıştırmaya izin verilen hedef uygulamaları seçin. İzin yoksa son adımda <kbd>⌘V</kbd> ile yapıştırın.

[![Lenta · Pano geçmişiniz elinizin altında](../media/guides/tr.png)](../media/guides/tr.png)

[Koyu mod](../media/en/panel-dark.png) · [Kompakt panel](../media/en/panel-compact.png) · [Ayarlar](../media/en/settings.png) · [Video (EN)](https://tsenilov.github.io/lenta/#demo) · [Video (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## Son yedi günün bağlantıları

Tür olarak bağlantıları, tarih aralığı olarak son yedi günü seçin. Filtreleri **akıllı koleksiyon** olarak kaydedin. Liste her gün yenilenir. Eşleşme sayısını görebilir ve kayıtlı kuralları değiştirmeden koleksiyon içinde arama yapabilirsiniz.

Temaları önizlemede karşılaştırın. Lenta’yı Uygulamalar klasöründen ilk kez açtığınızda oturum açarken otomatik başlatma etkinleşir. Bu ayarı her Mac’te ayrı ayrı kapatabilirsiniz.

## Gizlilik

Kaydı duraklatabilir veya kart menüsünden kaynak uygulamayı hariç tutarak bundan sonraki kopyaların kaydedilmesini önleyebilirsiniz. Başlangıçta hiçbir uygulama hariç tutulmaz. Yerel geçmiş şifrelidir ve hesap gerektirmez. Mac’leriniz arasında şifreli eşzamanlamayı açarsanız kayıtlı kurallardaki arama terimleri de eşzamanlanır. İmzalı resmî sürümde eşzamanlama ayarlarını açın, **Google ile oturum aç** seçeneğini belirleyin ve tarayıcıda erişim izni verin. Yetkisi hâlâ geçerli olan mevcut bağlantılar çalışmaya devam eder. Yerel derlemede oturum açma kullanılamıyorsa aşağıdaki resmî sürümü indirin.

Elle seçilen tüm Google Drive klasörlerinde eşleştirme kodlarını karşılaştır ve her iki Mac’te anahtar alışverişini onayla. Eski sürümler anahtarları otomatik olarak verebilir. Önizlemeler 0.5.34 sürümüne aittir. Paylaşılan klasörler için ayrıca güven onayı gerekir. Varsayılan gizli depolamada anahtar alışverişi otomatiktir.

## [macOS için Lenta’yı indir](https://github.com/tsenilov/lenta/releases/latest)

ZIP ve `SHA256SUMS` dosyalarını aynı sürümden indirin. Terminal’de iki dosyanın bulunduğu klasörde `shasum -a 256 -c SHA256SUMS` komutunu çalıştırın. Yalnızca sonuç `OK` ise devam edin.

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
