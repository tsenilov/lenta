<p align="center"><a href="https://tsenilov.github.io/lenta/ru.html"><img src="Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="README.md" lang="en">English</a> · <strong>Русский</strong> · <a href="docs/i18n/zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="docs/i18n/hi.md" lang="hi">हिन्दी</a> · <a href="docs/i18n/es.md" lang="es">Español</a> · <a href="docs/i18n/ar.md" lang="ar">العربية</a> · <a href="docs/i18n/fr.md" lang="fr">Français</a> · <a href="docs/LANGUAGES.md">Все языки</a></p>
<p align="center"><strong>История буфера обмена с поиском</strong><br>Находите и вставляйте тексты, ссылки, изображения и PDF. Работает офлайн без регистрации.</p>

<p align="center"><a href="https://github.com/tsenilov/lenta/releases/latest"><strong>Скачать для Mac</strong></a> · <a href="#установка">Установка</a> · <a href="https://tsenilov.github.io/lenta/ru.html">Сайт</a> · <a href="docs/USER-GUIDE.ru.md">Руководство</a></p>

<p align="center">Бесплатно · macOS 14+ · Apple Silicon &amp; Intel · <a href="https://github.com/tsenilov/lenta/releases/tag/v0.5.45">0.5.45</a> · <a href="LICENSE">GPLv3</a></p>

[![Как открыть историю, найти билет и вставить его в заметку](docs/media/ru/flow.webp)](https://tsenilov.github.io/lenta/ru.html#demo)

<p align="center"><a href="https://tsenilov.github.io/lenta/ru.html#demo">Смотреть видео · 20 с</a>　·　<a href="docs/media/ru/lenta-screencast.mp4">Обзор настроек · 67 с</a>　·　<a href="docs/MEDIA.md">Все снимки</a></p>

## Установка

1. Скачайте ZIP и `SHA256SUMS` из [одного выпуска](https://github.com/tsenilov/lenta/releases/latest). Откройте Терминал в папке с обоими файлами и выполните `shasum -a 256 -c SHA256SUMS`. Продолжайте только при результате `OK`.
2. Распакуйте архив и перенесите `Lenta.app` в «Программы». Откройте приложение и нажмите **Начать запись**.
3. Настройте автовставку в разделе **Настройки → Основные → Автовставка**. На macOS 27.3 и новее можно выбрать отдельные приложения или нажать **Разрешить для всех приложений**, чтобы открыть системное окно для одного общего разрешения. [Справка Apple о разрешениях](https://support.apple.com/ru-ru/149699). В более ранних версиях используется «Универсальный доступ». Вручную можно вставлять через <kbd>⌘V</kbd> без разрешения на управление приложениями.

Для управления мышью действуют те же разрешения. Профиль колеса выбирается в разделе **Настройки → Мышь**. **Точный** сохраняет нативный шаг для графических редакторов и досок.

> [!IMPORTANT]
> **Первый запуск.** У сборки нет подписи Apple Developer ID и нотариализации. Если macOS не может проверить разработчика, откройте [инструкцию по установке](docs/UPDATES.md) или [справку Apple](https://support.apple.com/en-us/102445). При сообщении о повреждении файла или вредоносном ПО остановитесь.

Для обновления откройте **Настройки → Обновления**. Sparkle проверит подпись архива. Аккаунт GitHub не нужен.

## Быстрый старт

Скопировали текст поверх нужной ссылки? Нажмите <kbd>⌃⌘V</kbd>, наберите часть адреса и нажмите <kbd>Return</kbd>, чтобы вставить ссылку.

| Действие | Клавиши по умолчанию |
| --- | --- |
| Открыть ленту | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd> |
| Выбрать карточку | <kbd>←</kbd> <kbd>→</kbd> |
| Посмотреть целиком | <kbd>Пробел</kbd> |
| Вставить выбранное | <kbd>Return</kbd> |
| Вставить одну из первых девяти карточек | <kbd>⌘</kbd> <kbd>1–9</kbd> |

## Умные коллекции

Создайте умную коллекцию «Билеты» по слову «Билет». Лента соберёт подходящие карточки из истории и будет добавлять новые. Введите «Порту» в поиске по коллекции, чтобы найти билеты в этот город.

[![Три билета на поезд в умной коллекции](docs/media/ru/porto-tickets.png)](docs/media/ru/porto-tickets.png)

Чтобы карточка сохранилась после автоочистки, закрепите её, добавьте в избранное или перенесите в обычную коллекцию.

[Светлая тема](docs/media/ru/porto-history.png) · [Тёмная тема](docs/media/ru/porto-dark.png) · [Темы](docs/media/ru/themes.png) · [Настройки](docs/media/ru/settings.png) · [Синхронизация](docs/media/ru/sync.png)

## Приватность и синхронизация

- **На этом Mac.** Лента шифрует историю и хранит её локально. Запись можно приостановить в строке меню.
- **Исключения.** Изначально список пуст. Пароль, скопированный обычным текстом, может попасть в историю. Добавьте нужные приложения в исключения в разделе **Настройки → Приватность**.
- **Spotlight.** Включите поиск карточек в системной выдаче в настройках приватности. Индекс локальный, область выбирается отдельно на каждом Mac.
- **На нескольких Mac.** [Синхронизация через Google Диск](docs/USER-GUIDE.ru.md#10-google-drive-и-второй-mac) включается по желанию. Лента шифрует историю до отправки. Если хотите настроить каждый Mac отдельно, отключите общие настройки до входа.

## Ресурсы

[Приватность](PRIVACY.md) · [Сборка из исходников](CONTRIBUTING.md#build-and-test) · [Языки](docs/LOCALIZATION.md)

[Изменения](docs/RELEASE-NOTES.ru.md) · [Безопасность](SECURITY.md) · [Участие в разработке](CONTRIBUTING.md) · [Лицензия](LICENSE) · [Компоненты](THIRD-PARTY.md)
