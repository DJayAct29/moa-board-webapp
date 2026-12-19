-- 모아보드 데이터베이스 설정
-- Supabase 대시보드의 SQL Editor에 전체를 붙여넣고 한 번 실행한다. 다시 실행해도 데이터는 지워지지 않는다.
--
-- 규칙 요약
--   보드 만들기·목록 : 로그인한 사람, 자기 보드만
--   보드·카드 보기   : 링크(보드 id)를 아는 사람. 전체 보드 목록은 아무도 볼 수 없다
--   카드 붙이기      : 링크를 아는 사람, 로그인 없이. 보드마다 300장까지, 1분에 60장까지
--   카드 지우기      : 그 보드의 주인만
--   보드 잠그기, 사진 받기 : 그 보드의 주인만

begin;

-- ---------- 테이블 ----------

create table if not exists public.boards (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title text not null check (char_length(btrim(title)) between 1 and 60),
  description text check (char_length(description) <= 200),
  created_at timestamptz not null default now()
);
-- 주인이 바꾸는 설정: 새 카드를 막을지, 사진을 받을지
alter table public.boards
  add column if not exists is_locked boolean not null default false,
  add column if not exists photos_allowed boolean not null default true;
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
grant update (is_locked, photos_allowed) on public.boards to authenticated;
grant select, delete on public.cards to authenticated;

drop policy if exists "주인은 자기 보드를 본다" on public.boards;
create policy "주인은 자기 보드를 본다" on public.boards
  for select to authenticated using (owner = (select auth.uid()));

drop policy if exists "로그인한 사람은 자기 보드를 만든다" on public.boards;
create policy "로그인한 사람은 자기 보드를 만든다" on public.boards
  for insert to authenticated with check (owner = (select auth.uid()));

drop policy if exists "주인은 자기 보드의 설정을 바꾼다" on public.boards;
create policy "주인은 자기 보드의 설정을 바꾼다" on public.boards
  for update to authenticated
  using (owner = (select auth.uid())) with check (owner = (select auth.uid()));

drop policy if exists "주인은 자기 보드의 카드를 본다" on public.cards;
create policy "주인은 자기 보드의 카드를 본다" on public.cards
  for select to authenticated
  using (exists (select 1 from public.boards b where b.id = board_id and b.owner = (select auth.uid())));

drop policy if exists "주인은 자기 보드의 카드를 지운다" on public.cards;
create policy "주인은 자기 보드의 카드를 지운다" on public.cards
  for delete to authenticated
  using (exists (select 1 from public.boards b where b.id = board_id and b.owner = (select auth.uid())));

-- ---------- 링크를 받은 사람이 쓰는 함수: 보드 id를 알아야만 결과가 나온다 ----------

-- 돌려주는 칸이 바뀌면 create or replace가 되지 않으므로 지우고 다시 만든다
drop function if exists public.get_board(uuid);
create function public.get_board(p_board_id uuid)
returns table (id uuid, title text, description text, created_at timestamptz, is_owner boolean,
               is_locked boolean, photos_allowed boolean)
language sql stable security definer set search_path = ''
as $$
  select b.id, b.title, b.description, b.created_at, coalesce(b.owner = auth.uid(), false),
         b.is_locked, b.photos_allowed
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

-- 지금 이 보드에 카드를 붙일 수 없는 이유를 오류 코드로 돌려준다. 붙일 수 있으면 null.
-- 코드별 안내 문구는 app.js의 ERROR_TEXT에 있다. 카드와 사진이 같은 규칙을 쓰며, 밖에서는 부를 수 없다
create or replace function public.card_block_code(p_board_id uuid, p_with_photo boolean)
returns text
language sql volatile security definer set search_path = ''
as $$
  select case
    when b.id is null then '23503'
    when b.is_locked then 'MB001'
    when p_with_photo and not b.photos_allowed then 'MB002'
    when (select count(*) from public.cards c where c.board_id = b.id) >= 300 then 'MB003'
    when (select count(*) from public.cards c
          where c.board_id = b.id and c.created_at > now() - interval '1 minute') >= 60 then 'MB004'
  end
  from (select p_board_id as id) asked
  left join public.boards b on b.id = asked.id;
$$;

create or replace function public.add_card(
  p_board_id uuid, p_author_name text, p_content text, p_color text, p_image_path text default null
)
returns public.cards
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_code text;
  v_card public.cards;
begin
  -- 같은 보드에 동시에 붙이면 한 명씩 차례로 센다. 그래야 300장을 넘지 않는다
  perform 1 from public.boards b where b.id = p_board_id for no key update;
  v_code := public.card_block_code(p_board_id, p_image_path is not null);
  if v_code is not null then
    raise exception 'card rejected' using errcode = v_code;
  end if;
  insert into public.cards (board_id, author_name, content, color, image_path)
  values (p_board_id, btrim(p_author_name), btrim(p_content), p_color, p_image_path)
  returning * into v_card;
  return v_card;
end;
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

-- 이 보드에 지금 사진을 올릴 수 있는지 확인한다. 사진 파일도 보드마다 300개까지다
create or replace function public.can_upload_photo(p_board_id text)
returns boolean
language sql volatile security definer set search_path = ''
as $$
  select exists (
      select 1 from public.boards b
      where b.id::text = p_board_id and public.card_block_code(b.id, true) is null)
    and (select count(*) from storage.objects o
         where o.bucket_id = 'card-photos' and o.name like p_board_id || '/%') < 300;
$$;

revoke all on function public.get_board(uuid) from public;
revoke all on function public.list_cards(uuid) from public;
revoke all on function public.add_card(uuid, text, text, text, text) from public;
revoke all on function public.list_my_boards() from public, anon;
revoke all on function public.can_upload_photo(text) from public;
revoke all on function public.card_block_code(uuid, boolean) from public, anon, authenticated;
grant execute on function public.get_board(uuid) to anon, authenticated;
grant execute on function public.list_cards(uuid) to anon, authenticated;
grant execute on function public.add_card(uuid, text, text, text, text) to anon, authenticated;
grant execute on function public.list_my_boards() to authenticated;
grant execute on function public.can_upload_photo(text) to anon, authenticated;

-- ---------- 사진 저장소: JPEG만, 한 장에 1MB까지 ----------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('card-photos', 'card-photos', true, 1048576, array['image/jpeg'])
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "모아보드: 있는 보드에만 사진을 올린다" on storage.objects;
drop policy if exists "모아보드: 카드를 받는 보드에만 사진을 올린다" on storage.objects;
create policy "모아보드: 카드를 받는 보드에만 사진을 올린다" on storage.objects
  for insert to anon, authenticated
  with check (
    bucket_id = 'card-photos'
    and name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'
    and public.can_upload_photo(split_part(name, '/', 1))
  );
drop function if exists public.board_exists(text); -- 예전 규칙이 쓰던 함수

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
