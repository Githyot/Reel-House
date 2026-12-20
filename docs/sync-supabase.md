# Sincronizar entre aparelhos (Supabase)

O Reelhouse pode manter iguais, no PC (Windows/Linux), no Android e no iPhone:

- biblioteca, favoritos, episódios assistidos e "continuar assistindo";
- áudio e legenda escolhidos por série;
- estantes de Imagens e Texto (biblioteca, capítulos lidos, histórico) e destaques;
- coleção de estudo (baralhos, cartas, revisões), progresso do Aprender, tempo de estudo, Jlab e knowledge.md;
- mídia das cartas (imagens, sons, clipes), se a opção estiver ligada.
- baralhos do AnkiWeb (botão "Implementar"): as cartas e o progresso vão sempre. Se a mídia do baralho passa de 25 MB, ela não sobe para o Supabase: vai só a relação (`study/sources.json`: id do baralho no AnkiWeb e nomes dos arquivos). No outro aparelho o app baixa o baralho de novo do AnkiWeb e grava só os sons e imagens que faltam; as cartas estudadas ficam como estão. O mesmo acontece depois de restaurar um backup sem mídia.

Ajustes, addons, extensões, logins e tudo de torrent ficam em cada aparelho. Nada disso vai para o servidor.

O servidor é **o seu próprio projeto Supabase** (o plano grátis basta). O app não vem com servidor nenhum.

## 1. Criar o projeto (uma vez)

1. Entre em <https://supabase.com>, crie uma conta e um projeto (qualquer nome e região perto de você).
2. No projeto, abra **SQL Editor > New query**, cole todo o conteúdo de [`sync-supabase.sql`](sync-supabase.sql) e clique em **Run**. Ele cria a tabela `rh_sync`, a função `rh_sync_commit` e o bucket privado `rh-sync`, cada um só acessível pela própria conta.
3. (Recomendado) Em **Authentication > Sign In / Providers > Email**, desligue **Confirm email**. Assim a conta funciona na hora. Se deixar ligado, ao criar a conta abra o e-mail do Supabase e clique no link (a página que abre pode dar erro, mas a conta fica confirmada).
4. Em **Project Settings > API** (ou **API Keys**), copie a **Project URL** (`https://xxxx.supabase.co`) e a chave **publishable** (`sb_publishable_…`; a antiga "anon" também serve). Nunca use a chave *secret* / *service_role* no app.

## 2. Em cada aparelho

- **PC e Android:** Preferências > Geral > Backup > **Sincronizar entre aparelhos**.
- **iPhone:** Mais > Preferências > Seus dados > **Sincronizar entre aparelhos**.

1. Cole a URL e a chave e toque em **Salvar servidor**.
2. No primeiro aparelho toque em **Criar conta** (e-mail + senha de 6 ou mais caracteres). Nos outros, use **Entrar** com a mesma conta.
3. Pronto: ao entrar, o app junta o que cada aparelho já tinha (nada é apagado na primeira vez). Depois sincroniza sozinho a cada poucos minutos com o app aberto e quando algo muda; o botão **Sincronizar agora** força na hora.

Os perfis ficam ligados à conta (desde 2026-12-20): o app entra numa conta só, a lista de perfis (nomes e fotos) fica nela, e cada perfil guarda biblioteca, progresso e estudo no seu próprio lugar (`p/<id>/…`; o perfil principal no topo, onde já estava). Entrando em outro aparelho aparecem as mesmas pessoas, cada uma com as suas coisas. Um perfil apagado num aparelho some nos outros.

## Traduzir com o Claude no chat

O mesmo projeto também serve para o Claude traduzir legendas, novels e páginas de mangá numa conversa: veja
[claude-chat-translate.md](claude-chat-translate.md).

## Como os conflitos são resolvidos

Cada aparelho guarda a última versão sincronizada de cada arquivo. Se o mesmo arquivo mudou em dois aparelhos, o app junta os dois:

- o que foi adicionado em qualquer lado fica (séries, capítulos lidos, episódios assistidos, cartas novas);
- o que foi apagado num lado e não mexido no outro sai;
- se o mesmo item mudou nos dois, vence o mais recente (pela hora do próprio item, como o progresso de um vídeo); numa carta de estudo revisada nos dois, vence a que tem mais revisões.

O que chega de outro aparelho é aplicado quando não há vídeo, leitor ou revisão aberta (para não atrapalhar); até lá a tela mostra que está esperando.

## Limites do plano grátis

- 500 MB de banco e 1 GB de arquivos: a coleção de estudo vai comprimida; a mídia de estudo é o que mais ocupa (dá para desligar "Mídia de estudo"). Arquivos de mídia acima de 45 MB não são enviados.
- O Supabase pausa projetos grátis sem uso por uma semana. Se acontecer, reative no painel; nada se perde.

## Onde fica cada coisa no código

- `src/sync.rs`: login (Supabase Auth), envio/recebimento (REST + Storage), fusão de 3 vias, testes.
- `src/controller_sync.rs`: uma conta para o app, a lista de perfis da conta (`a/profiles.json`, fotos em `a/<id>-avatar-….png`), a cada minuto (`sync_tick`), aplicar o que chegou, estado `sync` e comandos `sync_*`.
- Qt: `qt/qml/PrefsSync.qml`. iPhone: `apple/Sources/Views/SyncScreen.swift`.
- No aparelho: `<dados>/sync/server.json`, `<dados>/sync/account.json` (a conta), `<dados>/sync/<perfil>/` e `<dados>/sync/_shared/` (estado e cópias-base). Contas por perfil de versões antigas viram a conta do app (a do perfil principal). Essa pasta não entra nos backups (tem o token da conta).
