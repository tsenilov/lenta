<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Todos os idiomas</a></p>
<p align="center"><strong>Seu histórico da área de transferência, sempre à mão</strong><br>macOS 14+ · 0.5.45 (65) · GPLv3</p>

O link de ontem, uma frase para citar ou uma imagem para a próxima mensagem. O Lenta organiza textos, links, imagens e PDFs copiados em cartões na parte de baixo da tela.

Escolha <strong>Iniciar gravação</strong> e copie algo. Abra o painel com <kbd>⌃⌘V</kbd>. Pressione a barra de espaço para ver o cartão inteiro ou <kbd>⌘1–9</kbd> para colar um dos nove primeiros. No macOS 27.3 ou posterior, escolha nos ajustes do Lenta os apps de destino que podem receber a colagem automática. Sem permissão, conclua com <kbd>⌘V</kbd>.

[![Lenta · Seu histórico da área de transferência, sempre à mão](../media/guides/pt-BR.png)](../media/guides/pt-BR.png)

[Modo escuro](../media/en/panel-dark.png) · [Painel compacto](../media/en/panel-compact.png) · [Ajustes](../media/en/settings.png) · [Vídeo (EN)](https://tsenilov.github.io/lenta/#demo) · [Vídeo (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## Encontre os links dos últimos sete dias

Filtre os links por data e salve os filtros como uma **coleção inteligente**. Ela se atualiza sozinha. Confira o número de resultados e pesquise dentro da coleção sem alterar as regras salvas.

Veja uma prévia dos temas antes de escolher. Ao abrir o Lenta pela primeira vez na pasta Aplicativos, ele passa a iniciar automaticamente ao fazer login. Você pode desativar essa opção em cada Mac.

## Privacidade

Pause a gravação ou use o menu de um cartão para excluir o app de origem das próximas gravações. Por padrão, nenhum app fica de fora. O histórico local é criptografado e funciona sem conta. A sincronização criptografada entre seus Macs é opcional e inclui os termos de busca das regras salvas. Na versão oficial assinada, abra os ajustes de sincronização, escolha **Fazer login com o Google** e autorize o acesso no navegador. As conexões já existentes com autorização válida continuam funcionando. Se o login não estiver disponível na sua versão compilada localmente, baixe a versão oficial abaixo.

Em todas as pastas do Google Drive selecionadas manualmente, confira os códigos de emparelhamento e aprove a troca de chaves nos dois Macs. Versões anteriores podem fornecer as chaves automaticamente. As prévias são da versão 0.5.34. Pastas compartilhadas também exigem a confirmação de confiança. No armazenamento oculto padrão, a troca é automática.

## [Baixar o Lenta para macOS](https://github.com/tsenilov/lenta/releases/latest)

Baixe o ZIP e o arquivo `SHA256SUMS` da mesma versão. No Terminal, abra a pasta com os dois arquivos e execute `shasum -a 256 -c SHA256SUMS`. Só prossiga se o resultado for `OK`.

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
