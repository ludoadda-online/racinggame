-- Ludo Adda v99: Add premium board skins category ('board') + full admin coin/name/active control
-- Run this once in Supabase Dashboard -> SQL Editor. Safe to re-run (idempotent).

-- 1. Allow 'board' in cosmetics.kind and allow price 0 (free promos) up to 100000
do $$
declare r record;
begin
  for r in
    select conname from pg_constraint
    where conrelid = 'public.cosmetics'::regclass and contype = 'c'
  loop
    execute format('alter table public.cosmetics drop constraint %I', r.conname);
  end loop;
end $$;

alter table public.cosmetics add constraint cosmetics_id_check check (id ~ '^[a-z0-9_]{2,24}$');
alter table public.cosmetics add constraint cosmetics_kind_check check (kind in ('dice', 'token', 'frame', 'throws', 'board'));
alter table public.cosmetics add constraint cosmetics_price_check check (price between 0 and 100000);

-- 2. Seed the 4 modern premium boards (editable from Admin Panel)
insert into public.cosmetics (id, kind, name, price, sort) values
  ('board_royal',   'board', 'রয়েল উড 3D',       600, 41),
  ('board_marble',  'board', 'মার্বেল ও গোল্ড',   700, 42),
  ('board_neon',    'board', 'নিয়ন সাইবার',      800, 43),
  ('board_emerald', 'board', 'পান্না রাজপ্রাসাদ', 900, 44)
on conflict (id) do nothing;

-- 3. Update app_config note to include board skins
update public.app_config
  set note = 'সাজঘর চালু (ছক্কা, ঘুটি, ফ্রেম, প্যাক, বোর্ড)'
  where key = 'cosmetics_enabled';

-- 4. Allow price = 0 in buy_cosmetic (free promotional items)
create or replace function public.buy_cosmetic(p_item text, p_friend uuid default null, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; c public.cosmetics; f public.profiles; owner uuid; bal bigint; sent int;
        note text := nullif(left(regexp_replace(coalesce(p_note, ''), '[\r\n\t]+', ' ', 'g'), 40), '');
begin
  p := public.me_checked();
  if not public.cfgb('cosmetics_enabled', true) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  select * into c from public.cosmetics where id = p_item and active;
  if c.id is null then return jsonb_build_object('ok', false, 'reason', 'no_item'); end if;
  owner := coalesce(p_friend, p.id);
  if p_friend is not null then
    if p_friend = p.id then return jsonb_build_object('ok', false, 'reason', 'self'); end if;
    if not public.cfgb('gifts_enabled', true) then return jsonb_build_object('ok', false, 'reason', 'gifts_off'); end if;
    if not exists (select 1 from public.friendships where status = 'accepted' and least(requester, addressee) = least(p.id, p_friend) and greatest(requester, addressee) = greatest(p.id, p_friend)) then
      return jsonb_build_object('ok', false, 'reason', 'not_friend');
    end if;
    select * into f from public.profiles where id = p_friend;
    if f.id is null or f.banned then return jsonb_build_object('ok', false, 'reason', 'not_friend'); end if;
    select count(*) into sent from public.inventory where from_user = p.id and created_at > now() - interval '1 day';
    if sent >= public.cfgn('gift_daily_max', 10) then return jsonb_build_object('ok', false, 'reason', 'limit'); end if;
  end if;
  if exists (select 1 from public.inventory where user_id = owner and item = c.id) then
    return jsonb_build_object('ok', false, 'reason', 'owned');
  end if;
  if p.coins < c.price then return jsonb_build_object('ok', false, 'reason', 'coins', 'need', c.price - p.coins); end if;
  if c.price > 0 then
    bal := public.add_coins(p.id, -c.price, case when p_friend is null then 'item' else 'gift_item' end, c.id);
  else
    bal := p.coins;
  end if;
  insert into public.inventory (user_id, item, from_user, price) values (owner, c.id, case when p_friend is not null then p.id end, c.price);
  if p_friend is not null then
    insert into public.notifications (user_id, from_user, kind, title, body, data)
      values (p_friend, p.id, 'reward', p.name || ' তোমাকে উপহার দিয়েছে', '🎁 ' || c.name || coalesce(' · "' || note || '"', ''),
        jsonb_build_object('gift', c.id, 'kind', c.kind, 'item_name', c.name, 'avatar', p.avatar, 'from', p.id, 'name', p.name, 'note', note));
  end if;
  return jsonb_build_object('ok', true, 'coins', bal, 'item', c.id);
end $$;

-- 5. Allow equipping/unequipping 'board'
create or replace function public.equip_cosmetic(p_kind text, p_item text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; k text := case when p_kind in ('dice', 'token', 'frame', 'board') then p_kind end;
begin
  p := public.me_checked();
  if k is null then return jsonb_build_object('ok', false, 'reason', 'bad_kind'); end if;
  if p_item is not null and not exists (select 1 from public.inventory i join public.cosmetics c on c.id = i.item where i.user_id = p.id and i.item = p_item and c.kind = k) then
    return jsonb_build_object('ok', false, 'reason', 'not_owned');
  end if;
  update public.profiles set equip = case when p_item is null then coalesce(equip, '{}') - k else coalesce(equip, '{}') || jsonb_build_object(k, p_item) end
    where id = p.id returning * into p;
  return jsonb_build_object('ok', true, 'equip', p.equip);
end $$;

-- 6. Full admin control: coin price (0..100000), active on/off, and display name
create or replace function public.admin_set_cosmetic(p_id text, p_price int, p_active boolean, p_name text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.cosmetics;
        nm text := nullif(btrim(left(coalesce(p_name, ''), 40)), '');
begin
  perform public.admin_check();
  if p_price is null or p_price < 0 or p_price > 100000 then return jsonb_build_object('ok', false, 'reason', 'bad_price'); end if;
  update public.cosmetics
    set price = p_price,
        active = coalesce(p_active, active),
        name = coalesce(nm, name)
    where id = p_id
    returning * into c;
  if c.id is null then return jsonb_build_object('ok', false, 'reason', 'no_item'); end if;
  perform public.admin_note('cosmetic', null, jsonb_build_object('id', c.id, 'price', c.price, 'active', c.active, 'name', c.name));
  return jsonb_build_object('ok', true);
end $$;
