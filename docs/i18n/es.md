<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>El historial del portapapeles, a mano</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <strong>Español</strong> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Un enlace de ayer, una frase para citar o una imagen para tu próximo mensaje. Lenta reúne el texto, los enlaces, las imágenes y los PDF que copias en tarjetas al pie de la pantalla.

Elige <strong>Iniciar registro</strong> y copia algo. Abre el panel con <kbd>⌃⌘V</kbd>. Pulsa la barra espaciadora para ver la tarjeta completa o <kbd>⌘1–9</kbd> para pegar una de las nueve primeras. Sin permiso de accesibilidad, termina con <kbd>⌘V</kbd>.

[![Lenta · El historial del portapapeles, a mano](../media/guides/es.png)](../media/guides/es.png)

[Modo oscuro](../media/en/panel-dark.png) · [Panel compacto](../media/en/panel-compact.png) · [Ajustes](../media/en/settings.png) · [Vídeo (EN)](../media/en/lenta-screencast.mp4) · [Vídeo (RU)](../media/ru/lenta-screencast.mp4)

## Los enlaces de los últimos siete días

Guarda los filtros de tipo y fecha como **colección inteligente**. Se actualiza a diario con los enlaces de la última semana. Consulta el número de resultados y busca dentro de la colección sin cambiar las reglas guardadas.

Compara los temas en la vista previa. La primera vez que abras Lenta desde Aplicaciones, se activará el inicio automático al iniciar sesión. Puedes desactivarlo en cada Mac.

## Privacidad

Puedes pausar el registro o excluir la aplicación de origen desde el menú de una tarjeta para que no se guarden las próximas copias. Al principio no hay exclusiones. El historial local está cifrado y funciona sin cuenta. La sincronización cifrada entre tus Mac es opcional e incluye los términos de búsqueda de las reglas guardadas. En la versión oficial firmada, abre los ajustes de sincronización, elige **Iniciar sesión con Google** y autoriza el acceso en el navegador. Las conexiones existentes con autorización válida siguen funcionando. Si tu compilación local no permite iniciar sesión, descarga la versión oficial que encontrarás más abajo.

En todas las carpetas de Google Drive seleccionadas manualmente, compara los códigos de emparejamiento y aprueba el intercambio de claves en ambos Mac. Las versiones anteriores pueden entregar las claves automáticamente. Las vistas previas son de la versión 0.5.30. Las carpetas compartidas también requieren confirmar la confianza. En el almacenamiento oculto predeterminado, el intercambio es automático.

## [Descargar Lenta para macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Descomprime el ZIP y mueve `Lenta.app` a Aplicaciones. Si macOS bloquea la apertura, mantén activadas las protecciones y compila la app desde el código fuente.

Lenta busca nuevas versiones en GitHub automáticamente y sin token. Para instalar una, pulsa **Actualizar**.

**Ajustes → Actualizaciones** · Buscar actualizaciones · Comprobar automáticamente

## Instalación desde el código fuente

En un Mac con chip de Apple, Xcode y Python 3, abre una sesión gráfica independiente y ejecuta este comando desde la raíz del proyecto.

```sh
bash scripts/build-app.sh
```

Mueve `dist/Lenta.app` a `/Applications` y abre la aplicación.

[Guía (EN)](../USER-GUIDE.md) · [Guía (RU)](../USER-GUIDE.ru.md) · [Instalación desde el código fuente (EN)](../../CONTRIBUTING.md#build-and-test) · [Privacidad (EN)](../../PRIVACY.md) · [Seguridad (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
