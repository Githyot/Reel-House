# Traduzir com o Claude no chat (via Supabase)

Legendas, capítulos de light/web novel e o texto lido nas páginas de mangá (OCR dos balões) podem ser traduzidos
pelo **Claude numa conversa** em vez de um serviço automático. O app não chama IA nenhuma: ele grava os textos numa
tabela do **seu** projeto Supabase (o mesmo da [sincronização](sync-supabase.md)); você pede ao Claude no chat, ele
lê os pedidos, traduz e grava a tradução de volta; o app puxa a resposta e mostra.

Funciona igual no PC (Windows/Linux), no Android e no iPhone, porque tudo passa pelo núcleo do app
(`src/translators/chat.rs`).

## 1. Preparar (uma vez)

1. Tenha a sincronização configurada e a conta entrada (ver [sync-supabase.md](sync-supabase.md)).
2. Rode de novo **todo** o [`sync-supabase.sql`](sync-supabase.sql) no **SQL Editor** do Supabase. Ele é seguro de
   repetir e agora também cria a tabela `rh_translate` e a função `rh_translate_answer`.
3. No claude.ai, conecte o **conector Supabase** (Configurações > Conectores) e autorize o projeto da sincronização.
   É por ele que o Claude lê e grava os pedidos.

## 2. No app

Preferências > **Sincronizar entre aparelhos** > ligue **Traduzir com o Claude no chat**. Isso põe o tradutor
"Claude no chat (Supabase)" em: legendas automáticas, tradução forçada da legenda, leitor de Texto (novels),
leitor de Imagens (balões do mangá) e editor de balões. Dá para escolher lugar por lugar em Preferências >
Tradutores.

Depois é usar como sempre: abra o vídeo com legenda para traduzir, o capítulo da novel com "Traduzir para" ligado,
ou o capítulo do mangá com a leitura de texto/tradução ligada. Cada legenda, cada capítulo (em blocos de até 200
textos) e cada página de mangá vira **um pedido pendente**. As páginas de um capítulo entram todas na fila de uma
vez, então uma única mensagem no chat traduz tudo o que já foi lido.

O app espera até 20 minutos por pedido. Se o Claude ainda não respondeu, aparece "O Claude ainda não traduziu…";
o pedido continua salvo e, ao abrir de novo, a tradução que chegou nesse meio-tempo aparece na hora. Traduções
recebidas ficam guardadas no aparelho (não são pedidas de novo).

## 3. No chat

Escreva algo como: **"traduz os pedidos pendentes do ReelHouse"**. O Claude segue as instruções abaixo.

### Instruções para o Claude

Use o conector Supabase (ferramenta de SQL) no projeto da sincronização do ReelHouse.

1. Liste os pendentes:

   ```sql
   select id, kind, source, target, jsonb_array_length(items) as n, items
   from public.rh_translate where status = 'pending' order by created_at limit 20;
   ```

2. Para cada pedido, traduza **cada item** de `items` de `source` (`auto` = descubra) para `target` (código de
   idioma: `pt` = português do Brasil, `en`, `es`, `ja`…), mantendo **a mesma quantidade e a mesma ordem**:
   - `subtitle`: falas curtas, naturais, cabendo na tela; mantenha quebras de linha (`\n`) e marcas como `{\i1}`;
   - `novel`: parágrafos completos, prosa fluida, nomes e honoríficos consistentes no capítulo;
   - `manga`: os balões de uma página, na ordem de leitura; fala oral e curta, use o contexto da página toda;
     onomatopeias podem ser adaptadas;
   - um item vazio ou só símbolos volta igual.
3. Grave a resposta (array JSON de strings, com aspas e barras escapadas; use dollar quoting):

   ```sql
   select public.rh_translate_answer(123, $j$["tradução 1", "tradução 2"]$j$::jsonb);
   ```

   A função recusa se o número de itens não bater; corrija e tente de novo.
4. Se um pedido não der para traduzir, marque o erro (o app mostra a nota):

   ```sql
   update public.rh_translate set status = 'error', note = 'motivo curto' where id = 123;
   ```

5. Repita até não sobrar pendente e diga quantos pedidos foram traduzidos (por tipo).

Pedidos antigos podem ser apagados quando quiser:
`delete from public.rh_translate where status = 'done' and done_at < now() - interval '30 days';`

## Limites

- Não é na hora: a tradução só sai quando você pede no chat. Para tradução instantânea, use um tradutor
  automático ou uma chave de API (Claude, Gemini, GPT) em Preferências > Tradutores.
- Usa a conta da sincronização do perfil em uso. Sem conta entrada, o app avisa para entrar primeiro.
- O texto dos pedidos fica no seu projeto Supabase, visível só para a sua conta (e para você no painel).
