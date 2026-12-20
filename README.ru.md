<p align="center"><img src="Sources/Lenta/Resources/LentaRibbon.png" width="82" alt=""></p>
<h1 align="center">Лента</h1>
<p align="center"><strong>История буфера обмена для macOS 14 и новее</strong><br>0.5.32 · сборка 52 · GPLv3</p>

<p align="center"><a href="https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip"><strong>Скачать Ленту для macOS</strong></a> · <a href="#установка">Установка</a> · <a href="docs/media/ru/lenta-screencast.mp4">Обзор за 67 секунд</a> · <a href="docs/USER-GUIDE.ru.md">Руководство</a></p>

<p align="center"><a href="README.md">English</a> · <strong>Русский</strong> · <a href="docs/i18n/de.md">Deutsch</a> · <a href="docs/i18n/fr.md">Français</a> · <a href="docs/i18n/es.md">Español</a> · <a href="docs/i18n/it.md">Italiano</a> · <a href="docs/i18n/pt-BR.md">Português (Brasil)</a> · <a href="docs/i18n/ja.md">日本語</a> · <a href="docs/i18n/ko.md">한국어</a> · <a href="docs/i18n/zh-Hans.md">简体中文</a> · <a href="docs/i18n/pl.md">Polski</a> · <a href="docs/i18n/nl.md">Nederlands</a> · <a href="docs/i18n/zh-Hant.md">繁體中文</a> · <a href="docs/i18n/tr.md">Türkçe</a> · <a href="docs/i18n/id.md">Bahasa Indonesia</a> · <a href="docs/i18n/vi.md">Tiếng Việt</a> · <a href="docs/i18n/hi.md">हिन्दी</a> · <a href="docs/i18n/cs.md">Čeština</a> · <a href="docs/i18n/sv.md">Svenska</a> · <a href="docs/i18n/da.md">Dansk</a> · <a href="docs/i18n/nb.md">Norsk (bokmål)</a> · <a href="docs/i18n/kk.md">Қазақша</a></p>

Снимки и видео сделаны в [предыдущих версиях](docs/MEDIA.md).

[![Карточки с изображением, ссылкой и заметкой](docs/media/ru/panel-light.png)](docs/media/ru/panel-light.png)

Скопировали ссылку, а потом ещё пару строк текста? Нажмите <kbd>⌃⌘V</kbd> и выберите ссылку в истории. <kbd>Пробел</kbd> открывает просмотр, <kbd>Return</kbd> вставляет карточку. Для первых девяти карточек есть быстрые сочетания <kbd>⌘1–9</kbd>.

## Установка

1. Скачайте [ZIP с приложением](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) и [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS) из [релиза 0.5.32](https://github.com/tsenilov/lenta-macos/releases/tag/v0.5.32). В папке с обоими файлами выполните `shasum -a 256 -c SHA256SUMS`. Продолжайте, только если для архива получен результат `OK`.
2. Распакуйте ZIP и перенесите `Lenta.app` в «Программы». Если macOS блокирует запуск, оставьте защиту включённой и [соберите приложение из исходников](docs/UPDATES.md).
3. Откройте Ленту и нажмите **Начать запись**. Скопируйте пробную фразу и откройте панель. Для автовставки нужен «Универсальный доступ». Без него после выбора карточки нажмите <kbd>⌘V</kbd>.

По умолчанию Лента проверяет [обновления](docs/UPDATES.md) в GitHub Releases при запуске и каждые шесть часов. Токен не нужен. Когда появится новая версия, нажмите **Обновить**. Sparkle проверит подпись архива перед установкой.

## Поиск, который можно сохранить

Соберите **ссылки за неделю** из любых браузеров в умной коллекции. Перед сохранением редактор покажет число совпадений по всей загруженной истории. Для поездки можно сохранить правило «Билет», а внутри подборки ввести «Берлин». Очистите строку, чтобы снова увидеть все билеты.

[![Поиск по слову «Берлин» внутри коллекции «Билеты»](docs/media/ru/smart-search.png)](docs/media/ru/smart-search.png)

Подборка меняется вместе с историей. Чтобы карточка пережила автоочистку, закрепите её, добавьте в избранное или перенесите в обычную коллекцию.

## Оформление и фильтры

| [Сравните четыре темы](docs/media/ru/themes.png) | [Проверьте правило](docs/media/ru/smart-editor.png) |
|:---:|:---:|
| ![Образцы карточек](docs/media/ru/themes.png) | ![Правило «Билет» с тремя совпадениями](docs/media/ru/smart-editor.png) |

[Тёмный режим](docs/media/ru/panel-dark.png) · [Компактная панель](docs/media/ru/panel-compact.png) · [Основные настройки](docs/media/ru/settings.png) · [Синхронизация](docs/media/ru/sync.png) · [Обновления](docs/media/ru/updates.png) · [22 языка](docs/LOCALIZATION.md)

## Что сохраняется

- Локальная история текстов, ссылок, изображений и PDF зашифрована. Она работает без интернета и регистрации.
- Запись можно приостановить или исключить приложение прямо из меню карточки. При новой установке список исключений пуст, при обновлении существующие исключения сохраняются. Пароль, скопированный обычным текстом, может попасть в историю. Перед работой с личными данными проверьте **Настройки → Приватность**.
- Для [синхронизации через Google Drive](docs/USER-GUIDE.ru.md#10-google-drive-и-второй-mac) в официальной версии откройте **Настройки → Синхронизация**, нажмите **Войти через Google** и подтвердите доступ в браузере. Существующие подключения с действующей авторизацией продолжат работать. Если в локальной сборке вход недоступен, [скачайте официальный релиз](https://github.com/tsenilov/lenta-macos/releases/tag/v0.5.32). В любой выбранной вручную папке Drive сверяйте коды устройств и подтверждайте выдачу ключей на обоих Mac. В скрытом хранилище по умолчанию обмен автоматический. Старые версии могут выдавать ключи автоматически. История и коллекции передаются в зашифрованном виде. Общие настройки включены по умолчанию. На каждом устройстве можно выбрать собственные. Правила поиска синхронизируются вместе с коллекциями.
- При первом запуске из «Программ» Лента включает автозапуск. На каждом Mac его можно отключить в «Основных».

[Приватность](PRIVACY.md) · [Сборка из исходников](docs/UPDATES.md) · [Снимки и видео](docs/MEDIA.md)

<details>
<summary>Посмотреть короткое превью (0.5.30)</summary>

[![Десять кадров из русской демонстрации](docs/media/ru/screencast-preview.gif)](docs/media/ru/lenta-screencast.mp4)

</details>

[Изменения](docs/RELEASE-NOTES.ru.md) · [Безопасность](SECURITY.md) · [Участие в разработке](CONTRIBUTING.md) · [Лицензия](LICENSE) · [Компоненты](THIRD-PARTY.md)
