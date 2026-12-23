<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <strong>العربية</strong> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">كل اللغات</a></p>
<p align="center" dir="rtl"><strong>ابحث في سجل الحافظة</strong><br>اعثر على النصوص والروابط والصور وملفات PDF التي نسختها سابقًا والصقها من جديد. يعمل التطبيق دون اتصال بالإنترنت ودون حساب.</p>

<p align="center" dir="rtl"><a href="https://github.com/tsenilov/lenta/releases/latest"><strong>تنزيل التطبيق لأجهزة Mac</strong></a> · <a href="#التثبيت">التثبيت</a> · <a href="https://tsenilov.github.io/lenta/">الموقع</a> · <a href="../USER-GUIDE.md">دليل المستخدم بالإنجليزية</a></p>

<p align="center" dir="rtl">مجاني · <span dir="ltr">macOS 14</span> أو أحدث · معالجات Apple Silicon وIntel · <a href="https://github.com/tsenilov/lenta/releases/tag/v0.5.43">0.5.43</a> · <a href="../../LICENSE">GPLv3</a></p>

[![البحث في السجل وتجميع تذاكر القطار ولصق محتوى بطاقة](../media/en/flow.webp)](https://tsenilov.github.io/lenta/#demo)

<p align="center" dir="rtl"><a href="https://tsenilov.github.io/lenta/#demo">عرض بالإنجليزية · ٢٠ ثانية</a> · <a href="../media/en/lenta-screencast.mp4">جولة بالإنجليزية · ٦٧ ثانية</a> · <a href="../MEDIA.md">لقطات الشاشة</a></p>

<div dir="rtl" lang="ar">

هذه ترجمة عربية للدليل. واجهة التطبيق غير متاحة بالعربية حاليًا، لذا نورد أسماء الأوامر بالإنجليزية.

## التثبيت

1. نزّل أرشيف ZIP وملف `SHA256SUMS` من [الإصدار نفسه](https://github.com/tsenilov/lenta/releases/latest). افتح المجلد الذي يحتوي عليهما في تطبيق «الوحدة الطرفية» ونفّذ الأمر <code dir="ltr">shasum -a 256 -c SHA256SUMS</code>. تابع فقط إذا ظهرت النتيجة `OK` بجانب اسم الأرشيف.
2. فك ضغط الأرشيف، وانقل `Lenta.app` إلى مجلد «التطبيقات». افتح التطبيق واختر **Start recording** لبدء تسجيل ما تنسخه.
3. للصق التلقائي في macOS 27.3 أو أحدث، اختر التطبيق المستهدف في إعدادات Lenta وامنح الإذن لهذا التطبيق فقط. في الإصدارات الأقدم، استخدم «تسهيلات الاستخدام». يمكنك دائمًا اختيار بطاقة ثم الضغط على <kbd dir="ltr">⌘V</kbd>.

> **عند التشغيل لأول مرة.** لا يحمل هذا الإصدار توقيع Apple Developer ID ولم يخضع للتوثيق من Apple. إذا تعذّر على macOS التحقق من هوية المطوّر، فتحقّق من الملف وتأكد من أنك تثق بمصدره. بعد محاولة فتح التطبيق، انتقل إلى **إعدادات النظام ← الخصوصية والأمن** واختر **فتح على أية حال** إذا ظهر هذا الخيار لتطبيق Lenta. توقّف إذا أبلغك النظام بأن التطبيق تالف أو يحتوي على برمجيات ضارة. [دليل Apple](https://support.apple.com/ar-sa/102445).

للتحديث، افتح <strong dir="ltr">Settings → Updates</strong> واختر **Check for updates** ثم **Update**. يتحقق Sparkle من توقيع التحديث. لا تحتاج إلى حساب GitHub.

## البدء

هل نسخت شيئًا آخر بعد رابط ما زلت بحاجة إليه؟ اضغط على <kbd dir="ltr">⌃⌘V</kbd>، واكتب جزءًا من العنوان، ثم اضغط على <kbd>Return</kbd> للصق الرابط.

| الإجراء | الاختصار الافتراضي |
| --- | --- |
| فتح التطبيق | <span dir="ltr"><kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd></span> |
| تحديد بطاقة | <span dir="ltr"><kbd>←</kbd> <kbd>→</kbd></span> |
| معاينة المحتوى كاملًا | <kbd>Space</kbd> |
| لصق العنصر المحدد | <kbd>Return</kbd> |
| لصق محتوى إحدى البطاقات التسع الأولى | <span dir="ltr"><kbd>⌘</kbd> <kbd>1–9</kbd></span> |

## المجموعات الذكية

أنشئ مجموعة ذكية باسم «التذاكر» واختر «تذكرة» كلمةً للبحث. يجمع التطبيق البطاقات المطابقة من سجلك ويضيف إليها تلقائيًا كل بطاقة جديدة تطابق البحث. ابحث عن «بورتو» داخل المجموعة للعثور على تذاكر تلك المدينة.

[![ثلاث تذاكر قطار في مجموعة ذكية](../media/en/porto-tickets.png)](../media/en/porto-tickets.png)

للاحتفاظ ببطاقة عند التنظيف التلقائي، ثبّتها أو أضفها إلى المفضلة أو انقلها إلى مجموعة عادية.

[النمط الفاتح](../media/en/porto-history.png) · [النمط الداكن](../media/en/porto-dark.png) · [السمات](../media/en/themes.png) · [الإعدادات](../media/en/settings.png) · [المزامنة](../media/en/sync.png)

## الخصوصية والمزامنة

- **على جهازك.** يشفّر التطبيق السجل ويحفظه على جهاز Mac. يمكنك إيقاف التسجيل مؤقتًا من شريط القوائم.
- **استثناء التطبيقات.** لا يستثني التطبيق أي برامج تلقائيًا. قد تُحفظ كلمات المرور في السجل إذا نسختها كنص عادي. اختر التطبيقات التي تريد استثناءها من <strong dir="ltr">Settings → Privacy</strong>.
- **على عدة أجهزة Mac.** [المزامنة عبر Google Drive](../USER-GUIDE.md#10-connect-google-drive-and-another-mac) اختيارية. يشفّر التطبيق السجل قبل رفعه. لضبط كل جهاز على حدة، افتح <strong dir="ltr">Settings → Sync</strong> وأوقف خيار **Shared settings across all Macs** قبل تسجيل الدخول.

## موارد بالإنجليزية

[الخصوصية](../../PRIVACY.md) · [البناء من الشيفرة المصدرية](../../CONTRIBUTING.md#build-and-test) · [اللغات](../LOCALIZATION.md) · [الصور والفيديو](../MEDIA.md)

[ملاحظات الإصدار](../RELEASE-NOTES.md) · [الأمان](../../SECURITY.md) · [المساهمة](../../CONTRIBUTING.md) · [الترخيص](../../LICENSE) · [إشعارات مكوّنات الجهات الخارجية](../../THIRD-PARTY.md)

</div>
