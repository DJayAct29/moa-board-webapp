-- 모아보드 데이터베이스 설정
-- Supabase 대시보드의 SQL Editor에 전체를 붙여넣고 한 번 실행한다. 다시 실행해도 데이터는 지워지지 않는다.
--
-- 규칙 요약
--   보드 만들기·목록 : 로그인한 사람, 자기 보드만
--   보드·카드 보기   : 링크(보드 id)를 아는 사람. 전체 보드 목록은 아무도 볼 수 없다
--   카드 붙이기      : 링크를 아는 사람, 로그인 없이
--   카드 지우기      : 그 보드의 주인만

begin;

-- ---------- 테이블 ----------

create table if not exists public.boards (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title text not null check (char_length(btrim(title)) between 1 and 60),
  description text check (char_length(description) <= 200),
  created_at timestamptz not null default now()
);
create index if not exists boards_owner_idx on public.boards (owner, created_at desc);

create table if not exists public.cards (
  id uuid primary key default gen_random_uuid(),
  board_id uuid not null references public.boards (id) on delete cascade,
  author_name text not null check (char_length(btrim(author_name)) between 1 and 20),
  content text not null check (char_length(btrim(content)) between 1 and 1000),
  color text not null check (color in ('butter', 'peach', 'mint', 'sky', 'lilac', 'paper')),
  -- 사진은 이 보드의 폴더에 있는 파일만 가리킬 수 있다 (바깥 주소는 넣을 수 없다)
  image_path text check (image_path ~ ('^' || board_id::text || '/[0-9a-f-]{36}\.jpg$')),
  created_at timestamptz not null default now()
);
create index if not exists cards_board_idx on public.cards (board_id, created_at desc);

-- ---------- 접근 권한: 테이블을 직접 다루는 것은 로그인한 보드 주인뿐 ----------

alter table public.boards enable row level security;
alter table public.cards enable row level security;

revoke all on public.boards, public.cards from anon, authenticated;
grant select on public.boards to authenticated;
grant insert (title, description) on public.boards to authenticated;
grant select, delete on public.cards to authenticated;

drop policy if exists "주인은 자기 보드를 본다" on public.boards;
create policy "주인은 자기 보드를 본다" on public.boards
  for select to authenticated using (owner = (select auth.uid()));

drop policy if exists "로그인한 사람은 자기 보드를 만든다" on public.boards;
create policy "로그인한 사람은 자기 보드를 만든다" on public.boards
  for insert to authenticated with check (owner = (select auth.uid()));

drop policy if exists "주인은 자기 보드의 카드를 본다" on public.cards;
create policy "주인은 자기 보드의 카드를 본다" on public.cards
  for select to authenticated
  using (exists (select 1 from public.boards b where b.id = board_id and b.owner = (select auth.uid())));

drop policy if exists "주인은 자기 보드의 카드를 지운다" on public.cards;
create policy "주인은 자기 보드의 카드를 지운다" on public.cards
  for delete to authenticated
  using (exists (select 1 from public.boards b where b.id = board_id and b.owner = (select auth.uid())));

-- ---------- 링크를 받은 사람이 쓰는 함수: 보드 id를 알아야만 결과가 나온다 ----------

create or replace function public.get_board(p_board_id uuid)
returns table (id uuid, title text, description text, created_at timestamptz, is_owner boolean)
language sql stable security definer set search_path = ''
as $$
  select b.id, b.title, b.description, b.created_at, coalesce(b.owner = auth.uid(), false)
  from public.boards b
  where b.id = p_board_id;
$$;

-- 최신 300장만 돌려준다
create or replace function public.list_cards(p_board_id uuid)
returns setof public.cards
language sql stable security definer set search_path = ''
as $$
  select c.* from public.cards c
  where c.board_id = p_board_id
  order by c.created_at desc, c.id
  limit 300;
$$;

create or replace function public.add_card(
  p_board_id uuid, p_author_name text, p_content text, p_color text, p_image_path text default null
)
returns public.cards
language sql volatile security definer set search_path = ''
as $$
  insert into public.cards (board_id, author_name, content, color, image_path)
  values (p_board_id, btrim(p_author_name), btrim(p_content), p_color, p_image_path)
  returning *;
$$;

-- 내 보드 목록과 카드 수. 위의 RLS 규칙이 그대로 적용된다
create or replace function public.list_my_boards()
returns table (id uuid, title text, description text, created_at timestamptz, card_count bigint)
language sql stable security invoker set search_path = ''
as $$
  select b.id, b.title, b.description, b.created_at,
         (select count(*) from public.cards c where c.board_id = b.id)
  from public.boards b
  order by b.created_at desc;
$$;

-- 사진을 올릴 폴더 이름이 실제로 있는 보드인지 확인한다
create or replace function public.board_exists(p_board_id text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.boards b where b.id::text = p_board_id);
$$;

revoke all on function public.get_board(uuid) from public;
revoke all on function public.list_cards(uuid) from public;
revoke all on function public.add_card(uuid, text, text, text, text) from public;
revoke all on function public.list_my_boards() from public, anon;
revoke all on function public.board_exists(text) from public;
grant execute on function public.get_board(uuid) to anon, authenticated;
grant execute on function public.list_cards(uuid) to anon, authenticated;
grant execute on function public.add_card(uuid, text, text, text, text) to anon, authenticated;
grant execute on function public.list_my_boards() to authenticated;
grant execute on function public.board_exists(text) to anon, authenticated;

-- ---------- 사진 저장소: JPEG만, 한 장에 1MB까지 ----------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('card-photos', 'card-photos', true, 1048576, array['image/jpeg'])
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "모아보드: 있는 보드에만 사진을 올린다" on storage.objects;
create policy "모아보드: 있는 보드에만 사진을 올린다" on storage.objects
  for insert to anon, authenticated
  with check (
    bucket_id = 'card-photos'
    and name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'
    and public.board_exists(split_part(name, '/', 1))
  );

-- 파일을 지우려면 보기 권한도 필요하다
drop policy if exists "모아보드: 주인은 자기 보드의 사진을 본다" on storage.objects;
create policy "모아보드: 주인은 자기 보드의 사진을 본다" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'card-photos'
    and exists (select 1 from public.boards b
                where b.id::text = split_part(objects.name, '/', 1) and b.owner = (select auth.uid()))
  );

drop policy if exists "모아보드: 주인은 자기 보드의 사진을 지운다" on storage.objects;
create policy "모아보드: 주인은 자기 보드의 사진을 지운다" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'card-photos'
    and exists (select 1 from public.boards b
                where b.id::text = split_part(objects.name, '/', 1) and b.owner = (select auth.uid()))
  );

commit;
