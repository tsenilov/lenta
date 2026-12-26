<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <strong>Español</strong> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Más idiomas</a></p>
<p align="center"><strong>Busca en el historial del portapapeles</strong><br>Recupera y pega textos, enlaces, imágenes y PDF que copiaste antes. Funciona sin conexión y sin cuenta.</p>

<p align="center"><a href="https://github.com/tsenilov/lenta/releases/latest"><strong>Descargar para Mac</strong></a> · <a href="#instalación">Instalación</a> · <a href="https://tsenilov.github.io/lenta/">Sitio web</a> · <a href="../USER-GUIDE.md">Guía en inglés</a></p>

<p align="center">Gratis · macOS 14 o posterior · Apple Silicon e Intel · <a href="https://github.com/tsenilov/lenta/releases/tag/v0.5.44">0.5.44</a> · <a href="../../LICENSE">GPLv3</a></p>

[![Lenta en acción. Busca en el historial, agrupa billetes de tren y pega una tarjeta](../media/en/flow.webp)](https://tsenilov.github.io/lenta/#demo)

<p align="center"><a href="https://tsenilov.github.io/lenta/#demo">Demo en inglés · 20 s</a> · <a href="../media/en/lenta-screencast.mp4">Visita guiada en inglés · 67 s</a> · <a href="../media/guides/es.png">Captura en español</a></p>

## Instalación

1. Descarga el archivo ZIP y el fichero `SHA256SUMS` de la [misma versión](https://github.com/tsenilov/lenta/releases/latest). En Terminal, abre la carpeta que contiene ambos y ejecuta `shasum -a 256 -c SHA256SUMS`. Continúa solo si aparece `OK` junto al nombre del ZIP.
2. Descomprime el ZIP, mueve `Lenta.app` a Aplicaciones, abre la app y elige **Iniciar registro**.
3. En macOS 27.3 o posterior, elige la aplicación de destino en los ajustes de Lenta y concede permiso solo para esa aplicación. En versiones anteriores, usa **Accesibilidad**. Puedes pegar manualmente con <kbd>⌘V</kbd>.

> [!IMPORTANT]
> **Primer inicio.** Esta versión no tiene firma de Apple Developer ID ni está notarizada por Apple. Si macOS no puede verificar al desarrollador, comprueba el archivo y asegúrate de que confías en su origen. Tras intentar abrir Lenta, ve a **Ajustes del Sistema → Privacidad y seguridad** y elige **Abrir igualmente** si aparece para Lenta. Si macOS detecta software malicioso o indica que la app está dañada, detente. [Guía de Apple](https://support.apple.com/es-es/102445).

Para actualizar Lenta, abre **Ajustes → Actualizaciones**, pulsa **Buscar actualizaciones** y luego **Actualizar**. Sparkle verifica la firma de la actualización. No necesitas una cuenta de GitHub.

## Primeros pasos

¿Has copiado algo encima de un enlace que aún necesitas? Pulsa <kbd>⌃⌘V</kbd>, escribe parte de la dirección y pulsa <kbd>Retorno</kbd> para pegarlo.

| Acción | Atajo predeterminado |
| --- | --- |
| Abrir Lenta | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd> |
| Seleccionar una tarjeta | <kbd>←</kbd> <kbd>→</kbd> |
| Ver el contenido completo | <kbd>Espacio</kbd> |
| Pegar la selección | <kbd>Retorno</kbd> |
| Pegar una de las nueve primeras tarjetas | <kbd>⌘</kbd> <kbd>1–9</kbd> |

## Colecciones inteligentes

Crea una colección inteligente llamada «Billetes» con la palabra clave «billete». Lenta reúne las tarjetas que coinciden y añade las nuevas a medida que copias. Busca «Oporto» dentro de la colección para encontrar los billetes de esa ciudad.

[![Tres billetes de tren en una colección inteligente](../media/en/porto-tickets.png)](../media/en/porto-tickets.png)

Para evitar que la limpieza automática elimine una tarjeta, fíjala, añádela a Favoritos o muévela a una colección normal.

[Modo claro](../media/en/porto-history.png) · [Modo oscuro](../media/en/porto-dark.png) · [Temas](../media/en/themes.png) · [Ajustes](../media/en/settings.png) · [Sincronización](../media/en/sync.png)

## Privacidad y sincronización

- **En este Mac.** Lenta cifra el historial y lo guarda en tu Mac. Puedes pausar el registro desde la barra de menús.
- **Exclusiones.** Al principio no se excluye ninguna app. Una contraseña copiada como texto sin formato puede guardarse en el historial. Elige qué apps excluir en **Ajustes → Privacidad**.
- **Entre varios Mac.** La [sincronización con Google Drive](../USER-GUIDE.md#10-connect-google-drive-and-another-mac) es opcional. Lenta cifra el historial antes de subirlo. Para configurar cada Mac por separado, desactiva **Ajustes compartidos en todos los Mac** en **Ajustes → Sincronización** antes de iniciar sesión.

## Recursos

[Privacidad](../../PRIVACY.md) · [Compilar desde el código fuente](../../CONTRIBUTING.md#build-and-test) · [Idiomas](../LOCALIZATION.md) · [Capturas y vídeos](../MEDIA.md)

[Notas de la versión](../RELEASE-NOTES.md) · [Seguridad](../../SECURITY.md) · [Cómo contribuir](../../CONTRIBUTING.md) · [Licencia](../../LICENSE) · [Avisos de terceros](../../THIRD-PARTY.md)
