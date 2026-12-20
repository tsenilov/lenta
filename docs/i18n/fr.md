<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Le presse-papiers de votre Mac garde le fil</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <strong>Français</strong> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Un lien copié hier, une phrase à citer, une image à envoyer… Lenta réunit textes, liens, images et PDF sous forme de fiches en bas de l’écran.

Choisissez <strong>Démarrer l’enregistrement</strong> et copiez un élément. Ouvrez le panneau avec <kbd>⌃⌘V</kbd>. La barre d’espace affiche un aperçu et <kbd>⌘1–9</kbd> permet de coller l’une des neuf premières fiches. Sans autorisation d’accessibilité, terminez avec <kbd>⌘V</kbd>.

[![Lenta · Le presse-papiers de votre Mac garde le fil](../media/guides/fr.png)](../media/guides/fr.png)

[Mode sombre](../media/en/panel-dark.png) · [Barre compacte](../media/en/panel-compact.png) · [Réglages](../media/en/settings.png) · [Vidéo (EN)](../media/en/lenta-screencast.mp4) · [Vidéo (RU)](../media/ru/lenta-screencast.mp4)

## Retrouver les liens de la semaine

Enregistrez les filtres « liens » et « sept derniers jours » dans une **collection intelligente**. Elle se met à jour au fil des jours. Consultez le nombre de résultats et affinez votre recherche dans la collection sans modifier ses règles.

Comparez les thèmes grâce à l’aperçu. Au premier lancement depuis le dossier Applications, Lenta active l’ouverture à la connexion. Vous pouvez la désactiver sur chaque Mac.

## Confidentialité

Suspendez l’enregistrement ou excluez l’application d’origine depuis le menu d’une fiche pour les prochaines copies. Aucune application n’est exclue par défaut. L’historique local est chiffré et fonctionne sans compte. Si vous activez la synchronisation chiffrée entre vos Mac, elle inclut les termes de recherche des règles enregistrées. Dans la version officielle signée, ouvrez les réglages de synchronisation, choisissez **Se connecter avec Google** et autorisez l’accès dans le navigateur. Les connexions existantes dont l’autorisation est valide continuent de fonctionner. Si votre version compilée localement ne permet pas la connexion, téléchargez la version officielle ci-dessous.

Dans chaque dossier Google Drive sélectionné manuellement, comparez les codes de jumelage et approuvez l’échange de clés sur les deux Mac. Les anciennes versions peuvent distribuer les clés automatiquement. Les aperçus proviennent de la version 0.5.30. Les dossiers partagés nécessitent aussi une confirmation de confiance. Dans le stockage masqué par défaut, l’échange est automatique.

## [Télécharger Lenta pour macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Décompressez l’archive ZIP et placez `Lenta.app` dans Applications. Si macOS bloque l’ouverture, laissez les protections activées et compilez l’app à partir du code source.

Lenta recherche automatiquement les nouvelles versions sur GitHub sans jeton. Pour installer une mise à jour, cliquez sur **Mettre à jour**.

**Réglages → Mises à jour** · Rechercher des mises à jour · Vérifier automatiquement

## Installation à partir du code source

Sur un Mac avec puce Apple, Xcode et Python 3, ouvrez une session graphique dédiée et lancez cette commande à la racine du projet.

```sh
bash scripts/build-app.sh
```

Déplacez `dist/Lenta.app` dans `/Applications`, puis ouvrez l’application.

[Guide (EN)](../USER-GUIDE.md) · [Guide (RU)](../USER-GUIDE.ru.md) · [Installation à partir du code source (EN)](../../CONTRIBUTING.md#build-and-test) · [Confidentialité (EN)](../../PRIVACY.md) · [Sécurité (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
