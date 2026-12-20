<p align="center"><a href="https://tsenilov.github.io/lenta-macos/ru.html"><img src="Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>История буфера обмена для Mac</strong><br>Тексты, ссылки, изображения и PDF под рукой. Работает без регистрации.</p>

<p align="center"><a href="https://github.com/tsenilov/lenta-macos/releases/latest"><strong>Скачать для Mac</strong></a>　·　<a href="#установка">Установка</a>　·　<a href="https://tsenilov.github.io/lenta-macos/ru.html">Сайт</a>　·　<a href="docs/USER-GUIDE.ru.md">Руководство</a></p>

[![Лента в работе. Поиск ссылки, коллекция билетов и тёмная тема](docs/media/ru/porto.gif)](https://tsenilov.github.io/lenta-macos/ru.html#demo)

<p align="center"><a href="https://tsenilov.github.io/lenta-macos/ru.html#demo">Смотреть видео · 20 с</a>　·　<a href="docs/media/ru/lenta-screencast.mp4">Обзор настроек · 67 с</a>　·　<a href="docs/MEDIA.md">Все снимки</a></p>

<p align="center">macOS 14+ · Apple Silicon &amp; Intel · <a href="https://github.com/tsenilov/lenta-macos/releases/tag/v0.5.34">0.5.34</a> · GPLv3</p>

<p align="center"><a href="README.md">English</a> · <strong>Русский</strong> · <a href="docs/i18n/de.md">Deutsch</a> · <a href="docs/i18n/fr.md">Français</a> · <a href="docs/i18n/es.md">Español</a> · <a href="docs/i18n/it.md">Italiano</a> · <a href="docs/i18n/pt-BR.md">Português (Brasil)</a> · <a href="docs/i18n/ja.md">日本語</a> · <a href="docs/i18n/ko.md">한국어</a> · <a href="docs/i18n/zh-Hans.md">简体中文</a> · <a href="docs/i18n/pl.md">Polski</a> · <a href="docs/i18n/nl.md">Nederlands</a> · <a href="docs/i18n/zh-Hant.md">繁體中文</a> · <a href="docs/i18n/tr.md">Türkçe</a> · <a href="docs/i18n/id.md">Bahasa Indonesia</a> · <a href="docs/i18n/vi.md">Tiếng Việt</a> · <a href="docs/i18n/hi.md">हिन्दी</a> · <a href="docs/i18n/cs.md">Čeština</a> · <a href="docs/i18n/sv.md">Svenska</a> · <a href="docs/i18n/da.md">Dansk</a> · <a href="docs/i18n/nb.md">Norsk (bokmål)</a> · <a href="docs/i18n/kk.md">Қазақша</a></p>

## Быстрый старт

Скопировали текст поверх нужной ссылки? Откройте ленту, наберите часть адреса и вставьте найденную карточку.

| Действие | Клавиши по умолчанию |
| --- | --- |
| Открыть ленту | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd> |
| Выбрать карточку | <kbd>←</kbd> <kbd>→</kbd> |
| Посмотреть целиком | <kbd>Пробел</kbd> |
| Вставить выбранное | <kbd>Return</kbd> |
| Вставить одну из первых девяти карточек | <kbd>⌘</kbd> <kbd>1–9</kbd> |

## Установка

1. Скачайте ZIP и `SHA256SUMS` из [одного выпуска](https://github.com/tsenilov/lenta-macos/releases/latest). В папке с ними выполните `shasum -a 256 -c SHA256SUMS`. Продолжайте только при результате `OK`.
2. Распакуйте архив и перенесите `Lenta.app` в «Программы». Откройте приложение и нажмите **Начать запись**.
3. Для автоматической вставки разрешите «Универсальный доступ». Без него после выбора карточки нажмите <kbd>⌘V</kbd>.

> **Первый запуск.** У сборки нет подписи Apple Developer ID и нотариализации. Если macOS не может проверить разработчика, откройте [инструкцию по установке](docs/UPDATES.md) или [справку Apple](https://support.apple.com/en-us/102445). При сообщении о повреждении файла или вредоносном ПО остановитесь.

Штатное обновление доступно в **Настройки → Обновления**. Sparkle проверяет подпись архива. Аккаунт GitHub не требуется.

## Умные коллекции

Создайте коллекцию «Билеты» по слову «Билет». Лента подберёт подходящие карточки из истории и будет добавлять новые. Введите «Порту» внутри коллекции, чтобы увидеть только нужные поездки.

[![Три билета на поезд в умной коллекции](docs/media/ru/porto-tickets.png)](docs/media/ru/porto-tickets.png)

Закрепите важную карточку, добавьте её в избранное или перенесите в обычную коллекцию, чтобы сохранить при автоочистке.

[Светлая тема](docs/media/ru/porto-history.png) · [Тёмная тема](docs/media/ru/porto-dark.png) · [Темы](docs/media/ru/themes.png) · [Настройки](docs/media/ru/settings.png) · [Синхронизация](docs/media/ru/sync.png)

## Приватность и синхронизация

- История хранится на Mac в зашифрованном виде. Запись можно приостановить. Автозапуск отключается в основных настройках.
- При новой установке список исключений пуст. Пароль, скопированный обычным текстом, может попасть в историю. Выберите приложения в разделе **Настройки → Приватность**.
- [Синхронизация через Google Диск](docs/USER-GUIDE.ru.md#10-google-drive-и-второй-mac) включается по желанию. Для отдельных настроек на Mac выключите общий доступ к настройкам до входа. В скрытой папке обмен ключами автоматический. Для выбранной вручную папки обновите оба Mac и сверьте коды на них.

[Приватность](PRIVACY.md) · [Сборка из исходников](docs/UPDATES.md) · [Языки](docs/LOCALIZATION.md)

[Изменения](docs/RELEASE-NOTES.ru.md) · [Безопасность](SECURITY.md) · [Участие в разработке](CONTRIBUTING.md) · [Лицензия](LICENSE) · [Компоненты](THIRD-PARTY.md)
