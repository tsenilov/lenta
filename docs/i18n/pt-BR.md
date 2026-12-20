<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Seu histórico da área de transferência, sempre à mão</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <strong>Português (Brasil)</strong> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

O link de ontem, uma frase para citar ou uma imagem para a próxima mensagem. O Lenta organiza textos, links, imagens e PDFs copiados em cartões na parte de baixo da tela.

Escolha <strong>Iniciar gravação</strong> e copie algo. Abra o painel com <kbd>⌃⌘V</kbd>. Pressione a barra de espaço para ver o cartão inteiro ou <kbd>⌘1–9</kbd> para colar um dos nove primeiros. Sem permissão de acessibilidade, conclua com <kbd>⌘V</kbd>.

[![Lenta · Seu histórico da área de transferência, sempre à mão](../media/guides/pt-BR.png)](../media/guides/pt-BR.png)

[Modo escuro](../media/en/panel-dark.png) · [Painel compacto](../media/en/panel-compact.png) · [Ajustes](../media/en/settings.png) · [Vídeo (EN)](../media/en/lenta-screencast.mp4) · [Vídeo (RU)](../media/ru/lenta-screencast.mp4)

## Encontre os links dos últimos sete dias

Filtre os links por data e salve os filtros como uma **coleção inteligente**. Ela se atualiza sozinha. Confira o número de resultados e pesquise dentro da coleção sem alterar as regras salvas.

Veja uma prévia dos temas antes de escolher. Ao abrir o Lenta pela primeira vez na pasta Aplicativos, ele passa a iniciar automaticamente ao fazer login. Você pode desativar essa opção em cada Mac.

## Privacidade

Pause a gravação ou use o menu de um cartão para excluir o app de origem das próximas gravações. Por padrão, nenhum app fica de fora. O histórico local é criptografado e funciona sem conta. A sincronização criptografada entre seus Macs é opcional e inclui os termos de busca das regras salvas. Na versão oficial assinada, abra os ajustes de sincronização, escolha **Fazer login com o Google** e autorize o acesso no navegador. As conexões já existentes com autorização válida continuam funcionando. Se o login não estiver disponível na sua versão compilada localmente, baixe a versão oficial abaixo.

Em todas as pastas do Google Drive selecionadas manualmente, confira os códigos de emparelhamento e aprove a troca de chaves nos dois Macs. Versões anteriores podem fornecer as chaves automaticamente. As prévias são da versão 0.5.30. Pastas compartilhadas também exigem a confirmação de confiança. No armazenamento oculto padrão, a troca é automática.

## [Baixar o Lenta para macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Descompacte o ZIP e mova `Lenta.app` para Aplicativos. Se o macOS bloquear a abertura, mantenha as proteções ativas e compile o app a partir do código-fonte.

O Lenta busca novas versões automaticamente no GitHub sem usar um token. Para instalar, clique em **Atualizar**.

**Ajustes → Atualizações** · Buscar atualizações · Verificar automaticamente

## Instalação pelo código-fonte

Em um Mac com Apple Silicon, Xcode e Python 3, abra uma sessão gráfica separada e execute este comando na pasta raiz do projeto.

```sh
bash scripts/build-app.sh
```

Mova `dist/Lenta.app` para `/Applications` e abra o aplicativo.

[Guia (EN)](../USER-GUIDE.md) · [Guia (RU)](../USER-GUIDE.ru.md) · [Instalação pelo código-fonte (EN)](../../CONTRIBUTING.md#build-and-test) · [Privacidade (EN)](../../PRIVACY.md) · [Segurança (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
