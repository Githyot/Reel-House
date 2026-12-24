# Estudar com o Claude no chat (cards do Estudo / Anki)

O Claude, numa conversa no claude.ai (por exemplo o seu chat de japonês), pode **ler os seus cards do Estudo**
(os baralhos no estilo Anki do app), **te testar na conversa** com as palavras deles, **marcar no app se você
acertou ou errou** (como uma revisão de verdade, com o agendador do app) e **pôr as palavras novas que ele te
ensina num baralho** (`Claude::Conversa`) para você revisar depois.

Tudo passa pelo **seu** projeto Supabase (o mesmo da [sincronização](sync-supabase.md)); o app não chama IA
nenhuma. Funciona no PC (Windows/Linux), no Android e no iPhone, porque está no núcleo do app (`src/tutor.rs`).

## 1. Preparar (uma vez)

1. Sincronização configurada e conta entrada (ver [sync-supabase.md](sync-supabase.md)).
2. Rode de novo **todo** o [`sync-supabase.sql`](sync-supabase.sql) no **SQL Editor** do Supabase (é seguro
   repetir). Ele cria as tabelas `rh_cards`, `rh_card_answers`, `rh_card_inbox` e as funções `rh_card_grade` e
   `rh_card_teach`.
3. No claude.ai, o **conector Supabase** ligado e com acesso ao projeto do ReelHouse. No projeto/chat de japonês,
   cole as instruções da seção 3 nas instruções do projeto (ou use a skill "reelhouse-anki-tutor").

## 2. No app

Preferências > **Sincronizar entre aparelhos** > ligue **Estudar com o Claude no chat**.

- Em até 1 minuto o app manda uma cópia legível dos cards (baralho, frente, verso, campos, estado, dia de
  revisão, intervalo, erros, última resposta). Depois só vão os cards que mudaram.
- A cada minuto ele busca o que o Claude mandou: **respostas** (o card é respondido com Errei/Difícil/Bom/Fácil,
  igual a revisar no app) e **palavras novas** (viram cards Basic no baralho `Claude::Conversa`, com leitura,
  significado, exemplo e de onde veio; uma palavra que já é a frente de outro card não é repetida).
- Com uma revisão aberta no app, o que o Claude mandou espera ela fechar.
- O resultado aparece na linha "Claude no chat" e no log (`[tutor]`).

## 3. Instruções para o Claude (cole no projeto do chat)

> Você é meu parceiro de conversa em japonês. Use o conector Supabase (SQL) no projeto **ReelHouse** para ler e
> atualizar meus cards do app ReelHouse. Perfil `main`, a menos que eu diga outro.
>
> **Ler o que estou estudando** (no começo da conversa e quando eu pedir):
> ```sql
> select card_id, deck, front, back, state, due_on, interval_days, lapses, last_answer
> from public.rh_cards where profile = 'main' and state <> 'suspended'
>   and (due_on <= current_date or last_answer > now() - interval '3 days')
> order by due_on nulls last limit 40;
> ```
> Outras: baralhos `select deck, count(*) from public.rh_cards where profile='main' group by 1 order by 1;`;
> mais difíceis `... order by lapses desc limit 20`; contexto de uma palavra
> `... where front ilike '%猫%' or back ilike '%猫%' or fields::text ilike '%猫%'`.
>
> **Testar na conversa:** use as palavras dos cards dentro de frases e perguntas naturais (não só "o que é X?").
> Quando eu usar ou entender (ou não) uma palavra de um card, registre:
> ```sql
> select public.rh_card_grade(<card_id>, <1|2|3|4>, 'o que eu respondi', 'nota curta');
> ```
> 1 = errei/não lembrei, 2 = lembrei com dificuldade, 3 = acertei, 4 = fácil/imediato. **Um registro por card por
> rodada** (não marque o mesmo card várias vezes seguidas). Diga o que marcou em uma linha.
>
> **Palavras novas que você me ensinar** (ou que eu pedir para salvar):
> ```sql
> select public.rh_card_teach('食べ物', 'comida', 'たべもの', '好きな食べ物は何？', 'conversa sobre restaurantes');
> ```
> (frente, significado, leitura, exemplo, contexto; 6º argumento opcional = baralho, padrão `Claude::Conversa`).
> Antes, veja se já existe: `select card_id, deck from public.rh_cards where front = '食べ物';`.
>
> **Conferir o que o app aplicou:**
> `select id, card_id, ease, status, result from public.rh_card_answers order by id desc limit 10;` e
> `select id, front, status, result from public.rh_card_inbox order by id desc limit 10;`
> (`pending` = o app ainda não pegou, ele busca a cada minuto quando está aberto).

## 4. Detalhes

- `rh_cards` é só uma cópia para leitura: mudar algo nela não muda o app (o app reescreve a linha). Para mudar o
  app use `rh_card_grade` / `rh_card_teach`.
- Cada resposta é pega por **um** aparelho só (`claimed` com o nome dele), aplicada e marcada `applied` (ou
  `error` com o motivo em `result`, por exemplo um card que não existe mais).
- O app guarda o que já mandou em `<dados>/sync/<perfil>/tutor.json`; apagar esse arquivo faz ele mandar tudo de
  novo.
