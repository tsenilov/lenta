<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <strong>Français</strong> · <a href="../LANGUAGES.md">Autres langues</a></p>
<p align="center"><strong>Recherchez dans l’historique du presse-papiers</strong><br>Retrouvez et collez les textes, liens, images et PDF que vous avez copiés. Lenta fonctionne hors ligne, sans compte.</p>

<p align="center"><a href="https://github.com/tsenilov/lenta/releases/latest"><strong>Télécharger pour Mac</strong></a> · <a href="#installation">Installation</a> · <a href="https://tsenilov.github.io/lenta/">Site web</a> · <a href="../USER-GUIDE.md">Guide en anglais</a></p>

<p align="center">Gratuit · macOS 14 ou version ultérieure · Apple Silicon et Intel · <a href="https://github.com/tsenilov/lenta/releases/tag/v0.5.45">0.5.45</a> · <a href="../../LICENSE">GPLv3</a></p>

[![Lenta en action. Recherche dans l’historique, regroupement des billets de train et collage d’une fiche](../media/en/flow.webp)](https://tsenilov.github.io/lenta/#demo)

<p align="center"><a href="https://tsenilov.github.io/lenta/#demo">Démo en anglais · 20 s</a> · <a href="../media/en/lenta-screencast.mp4">Visite guidée en anglais · 67 s</a> · <a href="../media/guides/fr.png">Capture en français</a></p>

## Installation

1. Téléchargez l’archive ZIP et le fichier `SHA256SUMS` de la [même version](https://github.com/tsenilov/lenta/releases/latest). Dans Terminal, placez-vous dans leur dossier et exécutez `shasum -a 256 -c SHA256SUMS`. Continuez uniquement si la mention `OK` apparaît à côté du nom de l’archive.
2. Décompressez l’archive, placez `Lenta.app` dans le dossier Applications, ouvrez l’app et choisissez **Démarrer l’enregistrement**.
3. Sous macOS 27.3 ou ultérieur, choisissez l’application cible dans les réglages de Lenta et autorisez uniquement cette application. Pour les versions précédentes, utilisez **Accessibilité**. Le collage manuel reste possible avec <kbd>⌘V</kbd>.

> [!IMPORTANT]
> **Premier lancement.** Cette version n’a ni signature Apple Developer ID ni notarisation par Apple. Si macOS ne peut pas vérifier l’identité du développeur, vérifiez le fichier et assurez-vous que sa source est fiable. Après avoir essayé d’ouvrir Lenta, allez dans **Réglages Système → Confidentialité et sécurité** et choisissez **Ouvrir quand même** si cette option est proposée pour Lenta. Si macOS signale un logiciel malveillant ou une app endommagée, arrêtez l’installation. [Guide d’Apple](https://support.apple.com/fr-fr/102445).

Pour mettre Lenta à jour, ouvrez **Réglages → Mises à jour**, puis cliquez sur **Rechercher des mises à jour** et **Mettre à jour**. Sparkle vérifie la signature de la mise à jour. Aucun compte GitHub n’est nécessaire.

## Premiers pas

Vous avez copié autre chose à la place d’un lien dont vous avez encore besoin ? Appuyez sur <kbd>⌃⌘V</kbd>, saisissez une partie de l’adresse et appuyez sur <kbd>Retour</kbd> pour coller le lien.

| Action | Raccourci par défaut |
| --- | --- |
| Ouvrir Lenta | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd> |
| Sélectionner une fiche | <kbd>←</kbd> <kbd>→</kbd> |
| Afficher le contenu complet | <kbd>Espace</kbd> |
| Coller la sélection | <kbd>Retour</kbd> |
| Coller l’une des neuf premières fiches | <kbd>⌘</kbd> <kbd>1–9</kbd> |

## Collections intelligentes

Créez une collection intelligente « Billets » avec le mot-clé « billet ». Lenta rassemble les fiches correspondantes et ajoute les nouvelles au fil de vos copies. Dans cette collection, recherchez « Porto » pour retrouver les billets qui concernent cette ville.

[![Trois billets de train dans une collection intelligente](../media/en/porto-tickets.png)](../media/en/porto-tickets.png)

Pour conserver une fiche lors du nettoyage automatique, épinglez-la, ajoutez-la aux favoris ou déplacez-la dans une collection classique.

[Mode clair](../media/en/porto-history.png) · [Mode sombre](../media/en/porto-dark.png) · [Thèmes](../media/en/themes.png) · [Réglages](../media/en/settings.png) · [Synchronisation](../media/en/sync.png)

## Confidentialité et synchronisation

- **Sur ce Mac.** Lenta chiffre votre historique et le conserve sur votre Mac. Vous pouvez suspendre l’enregistrement depuis la barre des menus.
- **Exclusions.** Aucune app n’est exclue par défaut. Un mot de passe copié en texte brut peut figurer dans l’historique. Choisissez les apps à exclure dans **Réglages → Confidentialité**.
- **Sur plusieurs Mac.** La [synchronisation via Google Drive](../USER-GUIDE.md#10-connect-google-drive-and-another-mac) est facultative. Lenta chiffre l’historique avant de l’envoyer. Pour configurer chaque Mac séparément, désactivez **Réglages communs à tous les Mac** dans **Réglages → Synchronisation** avant de vous connecter.

## Ressources

[Confidentialité](../../PRIVACY.md) · [Compilation à partir du code source](../../CONTRIBUTING.md#build-and-test) · [Langues](../LOCALIZATION.md) · [Captures et vidéos](../MEDIA.md)

[Notes de version](../RELEASE-NOTES.md) · [Sécurité](../../SECURITY.md) · [Contribuer](../../CONTRIBUTING.md) · [Licence](../../LICENSE) · [Mentions relatives aux composants tiers](../../THIRD-PARTY.md)
