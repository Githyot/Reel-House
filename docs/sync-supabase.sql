-- Reelhouse: sync between devices (src/sync.rs). Run this once in your Supabase project:
-- Dashboard > SQL Editor > New query > paste everything > Run. Running it again is safe.

-- One row per synced file per account. `blob` names the file's content in Storage (bucket rh-sync).
create table if not exists public.rh_sync (
  user_id    uuid    not null default auth.uid() references auth.users (id) on delete cascade,
  path       text    not null check (char_length(path) between 1 and 200),
  rev        bigint  not null default 1,
  blob       text    not null,
  size       bigint  not null default 0,
  changed_at bigint  not null default 0,
  device     text    not null default '',
  updated_at timestamptz not null default now(),
  primary key (user_id, path)
);

alter table public.rh_sync enable row level security;

drop policy if exists "rh_sync: own rows" on public.rh_sync;
create policy "rh_sync: own rows" on public.rh_sync
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

revoke all on public.rh_sync from anon;
grant select, insert, update, delete on public.rh_sync to authenticated;

-- Writes a file's row only when its rev is still the one the device last saw (0 = no row yet).
-- Returns the new rev, or -1 when another device wrote first (the app then merges and tries again).
create or replace function public.rh_sync_commit(
  p_path text, p_blob text, p_size bigint, p_changed_at bigint, p_device text, p_base bigint
) returns bigint
language plpgsql
security invoker
set search_path = public
as $$
declare
  r bigint;
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  if p_base = 0 then
    insert into public.rh_sync (user_id, path, rev, blob, size, changed_at, device)
    values (auth.uid(), p_path, 1, p_blob, p_size, p_changed_at, p_device)
    on conflict (user_id, path) do nothing
    returning rev into r;
  else
    update public.rh_sync
       set rev = rev + 1, blob = p_blob, size = p_size, changed_at = p_changed_at, device = p_device, updated_at = now()
     where user_id = auth.uid() and path = p_path and rev = p_base
    returning rev into r;
  end if;
  return coalesce(r, -1);
end;
$$;

revoke all on function public.rh_sync_commit(text, text, bigint, bigint, text, bigint) from public, anon;
grant execute on function public.rh_sync_commit(text, text, bigint, bigint, text, bigint) to authenticated;

-- Private bucket for the files' content and the study media: <user id>/d/... and <user id>/m/...
insert into storage.buckets (id, name, public)
values ('rh-sync', 'rh-sync', false)
on conflict (id) do nothing;

drop policy if exists "rh-sync: read own" on storage.objects;
drop policy if exists "rh-sync: add own" on storage.objects;
drop policy if exists "rh-sync: change own" on storage.objects;
drop policy if exists "rh-sync: delete own" on storage.objects;

create policy "rh-sync: read own" on storage.objects for select to authenticated
  using (bucket_id = 'rh-sync' and (storage.foldername(name))[1] = (select auth.uid()::text));
create policy "rh-sync: add own" on storage.objects for insert to authenticated
  with check (bucket_id = 'rh-sync' and (storage.foldername(name))[1] = (select auth.uid()::text));
create policy "rh-sync: change own" on storage.objects for update to authenticated
  using (bucket_id = 'rh-sync' and (storage.foldername(name))[1] = (select auth.uid()::text))
  with check (bucket_id = 'rh-sync' and (storage.foldername(name))[1] = (select auth.uid()::text));
create policy "rh-sync: delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'rh-sync' and (storage.foldername(name))[1] = (select auth.uid()::text));

-- ---------------------------------------------------------------------------------------------------------------
-- Translation by Claude in the chat (src/translators/chat.rs; guide docs/claude-chat-translate.md).
-- The app writes texts here (subtitles, novel paragraphs, text read on manga pages) with status 'pending'; Claude,
-- in a chat with the Supabase connector, translates them and writes `result` (same number of items) with
-- status 'done'; the app picks the answer up. Same texts + languages = same `hash` = one request.
create table if not exists public.rh_translate (
  id         bigint generated always as identity primary key,
  user_id    uuid    not null default auth.uid() references auth.users (id) on delete cascade,
  kind       text    not null default 'other' check (kind in ('subtitle', 'novel', 'manga', 'other')),
  source     text    not null default 'auto',
  target     text    not null,
  hash       text    not null check (char_length(hash) between 8 and 80),
  items      jsonb   not null check (jsonb_typeof(items) = 'array'),
  status     text    not null default 'pending' check (status in ('pending', 'done', 'error')),
  result     jsonb,
  note       text    not null default '',
  device     text    not null default '',
  created_at timestamptz not null default now(),
  done_at    timestamptz,
  unique (user_id, hash)
);

create index if not exists rh_translate_pending on public.rh_translate (created_at) where status = 'pending';

alter table public.rh_translate enable row level security;

drop policy if exists "rh_translate: own rows" on public.rh_translate;
create policy "rh_translate: own rows" on public.rh_translate
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

revoke all on public.rh_translate from anon;
grant select, insert, update, delete on public.rh_translate to authenticated;

-- For Claude: saves the translation of one request, checking that it has one item per text.
create or replace function public.rh_translate_answer(p_id bigint, p_result jsonb) returns void
language plpgsql
set search_path = public
as $$
declare
  n int;
begin
  select jsonb_array_length(items) into n from public.rh_translate where id = p_id;
  if n is null then
    raise exception 'request % not found', p_id;
  end if;
  if jsonb_typeof(p_result) <> 'array' or jsonb_array_length(p_result) <> n then
    raise exception 'request % has % texts; the answer must be an array of % strings', p_id, n, n;
  end if;
  update public.rh_translate set result = p_result, status = 'done', note = '', done_at = now() where id = p_id;
end;
$$;

-- only the dashboard / the connector (service role) answers; the app never does
revoke all on function public.rh_translate_answer(bigint, jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- Study with Claude in the chat (src/tutor.rs; guide docs/claude-chat-anki.md).
-- The app keeps a readable copy of its Study cards (the Anki decks) in rh_cards. Claude, in a chat with the
-- Supabase connector, reads them, quizzes the person, writes how they did into rh_card_answers (the app answers the
-- card with its scheduler) and the words it taught into rh_card_inbox (the app makes cards of them).
create table if not exists public.rh_cards (
  user_id       uuid    not null default auth.uid() references auth.users (id) on delete cascade,
  profile       text    not null default 'main',
  card_id       bigint  not null,
  note_id       bigint  not null,
  deck          text    not null default '',
  front         text    not null default '',
  back          text    not null default '',
  fields        jsonb   not null default '{}'::jsonb,
  tags          text    not null default '',
  state         text    not null default 'new' check (state in ('new', 'learning', 'review', 'relearning', 'suspended')),
  due_on        date,
  interval_days integer not null default 0,
  ease          real    not null default 0,
  reps          integer not null default 0,
  lapses        integer not null default 0,
  last_answer   timestamptz,
  hash          text    not null default '',
  updated_at    timestamptz not null default now(),
  primary key (user_id, profile, card_id)
);

create index if not exists rh_cards_deck on public.rh_cards (user_id, profile, deck);
create index if not exists rh_cards_due on public.rh_cards (user_id, profile, due_on) where state <> 'suspended';

alter table public.rh_cards enable row level security;

drop policy if exists "rh_cards: own rows" on public.rh_cards;
create policy "rh_cards: own rows" on public.rh_cards
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

revoke all on public.rh_cards from anon;
grant select, insert, update, delete on public.rh_cards to authenticated;

-- How the person did on a card in the chat: ease 1 again, 2 hard, 3 good, 4 easy.
create table if not exists public.rh_card_answers (
  id         bigint generated always as identity primary key,
  user_id    uuid    not null default auth.uid() references auth.users (id) on delete cascade,
  profile    text    not null default 'main',
  card_id    bigint  not null,
  ease       smallint not null check (ease between 1 and 4),
  said       text    not null default '',
  note       text    not null default '',
  status     text    not null default 'pending' check (status in ('pending', 'claimed', 'applied', 'error')),
  device     text    not null default '',
  result     text    not null default '',
  created_at timestamptz not null default now(),
  applied_at timestamptz
);

create index if not exists rh_card_answers_open on public.rh_card_answers (user_id, profile, id) where status in ('pending', 'claimed');

alter table public.rh_card_answers enable row level security;

drop policy if exists "rh_card_answers: own rows" on public.rh_card_answers;
create policy "rh_card_answers: own rows" on public.rh_card_answers
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

revoke all on public.rh_card_answers from anon;
grant select, insert, update, delete on public.rh_card_answers to authenticated;

-- Words Claude taught, to become Basic cards (deck empty = 'Claude::Conversa').
create table if not exists public.rh_card_inbox (
  id         bigint generated always as identity primary key,
  user_id    uuid    not null default auth.uid() references auth.users (id) on delete cascade,
  profile    text    not null default 'main',
  deck       text    not null default '',
  front      text    not null check (char_length(front) between 1 and 500),
  back       text    not null default '',
  reading    text    not null default '',
  example    text    not null default '',
  context    text    not null default '',
  tags       text    not null default 'claude-chat',
  status     text    not null default 'pending' check (status in ('pending', 'claimed', 'added', 'duplicate', 'error')),
  device     text    not null default '',
  result     text    not null default '',
  card_id    bigint,
  created_at timestamptz not null default now(),
  added_at   timestamptz
);

create index if not exists rh_card_inbox_open on public.rh_card_inbox (user_id, profile, id) where status in ('pending', 'claimed');

alter table public.rh_card_inbox enable row level security;

drop policy if exists "rh_card_inbox: own rows" on public.rh_card_inbox;
create policy "rh_card_inbox: own rows" on public.rh_card_inbox
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

revoke all on public.rh_card_inbox from anon;
grant select, insert, update, delete on public.rh_card_inbox to authenticated;

-- For Claude: the account whose cards are in rh_cards for a profile (an error when there are several: pass p_user).
create or replace function public.rh_card_owner(p_profile text default 'main', p_user uuid default null) returns uuid
language plpgsql
stable
set search_path = public
as $$
declare
  n int;
  u uuid;
begin
  if p_user is not null then
    return p_user;
  end if;
  select count(distinct user_id), min(user_id::text)::uuid into n, u from public.rh_cards where profile = p_profile;
  if n = 0 then
    select count(*), min(id::text)::uuid into n, u from auth.users;
  end if;
  if n <> 1 then
    raise exception 'there are % accounts; pass p_user', n;
  end if;
  return u;
end;
$$;

-- For Claude: how the person did on a card (1 again, 2 hard, 3 good, 4 easy). Returns the answer's id.
create or replace function public.rh_card_grade(p_card_id bigint, p_ease int, p_said text default '', p_note text default '', p_profile text default 'main', p_user uuid default null) returns bigint
language plpgsql
set search_path = public
as $$
declare
  u uuid := public.rh_card_owner(p_profile, p_user);
  r bigint;
begin
  if not exists (select 1 from public.rh_cards where user_id = u and profile = p_profile and card_id = p_card_id) then
    raise exception 'card % is not in rh_cards (profile %)', p_card_id, p_profile;
  end if;
  insert into public.rh_card_answers (user_id, profile, card_id, ease, said, note)
  values (u, p_profile, p_card_id, p_ease, coalesce(p_said, ''), coalesce(p_note, ''))
  returning id into r;
  return r;
end;
$$;

-- For Claude: a word it taught becomes a card (front = the word; back = meaning). Returns the request's id.
create or replace function public.rh_card_teach(p_front text, p_back text default '', p_reading text default '', p_example text default '', p_context text default '', p_deck text default '', p_profile text default 'main', p_user uuid default null) returns bigint
language plpgsql
set search_path = public
as $$
declare
  u uuid := public.rh_card_owner(p_profile, p_user);
  r bigint;
begin
  insert into public.rh_card_inbox (user_id, profile, deck, front, back, reading, example, context)
  values (u, p_profile, coalesce(p_deck, ''), trim(p_front), coalesce(p_back, ''), coalesce(p_reading, ''), coalesce(p_example, ''), coalesce(p_context, ''))
  returning id into r;
  return r;
end;
$$;

-- only the dashboard / the connector (service role) uses these; the app never does
revoke all on function public.rh_card_owner(text, uuid) from public, anon, authenticated;
revoke all on function public.rh_card_grade(bigint, int, text, text, text, uuid) from public, anon, authenticated;
revoke all on function public.rh_card_teach(text, text, text, text, text, text, text, uuid) from public, anon, authenticated;
