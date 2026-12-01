# Testes pelo Claude (servidor MCP)

O Reelhouse para desktop (Windows e Linux) pode abrir um servidor **MCP** (Model Context Protocol) local. Com ele, o
Claude Code rodando no mesmo computador usa o app de verdade para testar: lê o log e o estado do núcleo, vê a janela,
clica, rola, digita e roda uma linha de QML.

Código: `qt/src/mcpserver.cpp` / `mcpserver.h`. Ajustes: `general.mcp_server` (padrão desligado) e `general.mcp_port`
(padrão 47615).

## Ligar

1. Preferências > Geral > Sistema > **Avançado** > **Testes pelo Claude (MCP)** > "Permitir que o Claude teste o app".
2. Clique em **Copiar** em "Comando para o Claude Code" e rode a linha num terminal do mesmo PC:

   ```sh
   claude mcp add --scope user --transport http reelhouse http://127.0.0.1:47615/mcp --header "Authorization: Bearer <chave>"
   ```

3. `claude mcp list` deve mostrar `reelhouse: ... ✓ Connected` enquanto o app está aberto.

Para uma execução só (sem mexer nos ajustes): `REELHOUSE_MCP=1 reelhouse` (porta com `REELHOUSE_MCP_PORT`).

## Segurança

- Escuta só em `127.0.0.1`: outros aparelhos da rede não alcançam.
- Toda chamada precisa da chave (`Authorization: Bearer …`), guardada em `<pasta de dados>/mcp-token.txt`. "Nova chave"
  troca a chave; os clientes antigos param de funcionar.
- Cabeçalhos `Host` e `Origin` que não sejam locais são recusados (uma página da web não consegue usar o servidor).
- Cada chamada fica no log como `[mcp] <ferramenta> ok em N ms`; comandos e `qml_eval` aparecem com o conteúdo.
- Android não tem o servidor.

## Ferramentas

| Ferramenta | O que faz |
|---|---|
| `app_info` | versão, sistema, pastas, tamanho da janela, modo/aba/página atual, popups abertos, foco |
| `get_state` | um estado do núcleo como JSON (`library`, `torrents`, `player`, `study`, `prefs`…), com `path` opcional |
| `run_command` | o mesmo `Core.cmd({...})` que as páginas mandam |
| `read_log` | fim do `debug/reelhouse-qt.log` (ou outro arquivo da pasta debug), com filtro |
| `screenshot` | imagem da janela (JPEG ou PNG) — só quando o dono permitir imagens |
| `ui_tree` | itens visíveis com texto, posição e se são clicáveis/campos de texto, numerados |
| `ui_click` | clica por índice do `ui_tree`, por texto ou por x/y |
| `ui_scroll` | roda do mouse sobre um ponto ou item |
| `ui_key` | tecla ou atalho (`Escape`, `Ctrl+F`, `Alt+Left`…) |
| `ui_type` | digita no campo com foco (opção `enter`) |
| `qml_eval` | expressão JavaScript no escopo do `Main.qml` (`win`, `Core`, `Theme`…) |
| `wait` | espera alguns milissegundos |

Os cliques e teclas seguem o mesmo caminho da entrada real (`QWindowSystemInterface`, como o QTest), então atalhos do
QML, duplo clique e hover funcionam. Sem o módulo privado `Qt6::GuiPrivate` no build, os eventos vão direto para a
janela (atalhos `Shortcut` podem não disparar).

## Transporte

MCP "Streamable HTTP" sem streams: `POST /mcp` com JSON-RPC 2.0 (um objeto ou lote) responde `application/json`;
notificações respondem `202`. `GET` responde `405` (sem SSE). Versões do protocolo aceitas: 2025-06-18, 2025-03-26,
2024-11-05.
