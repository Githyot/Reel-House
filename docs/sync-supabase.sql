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
