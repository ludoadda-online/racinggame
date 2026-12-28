-- Ludo Adda v110: Native Android (FCM) + Browser (Web Push / VAPID) Push Notification System
-- Safe, idempotent migration. Existing profiles, coins, tournaments & notifications are untouched.
-- Run once in Supabase Dashboard -> SQL Editor.

-- ---------------------------------------------------------------- 1. App config for Browser Web Push
insert into public.app_config (key, value, note) values
  ('web_push_enabled', 'true'::jsonb, 'ব্রাউজারে ওয়েব পুশ নোটিফিকেশন চালু/বন্ধ'),
  ('web_push_vapid_public', '""'::jsonb, 'Web Push VAPID Public Key (Supabase Secret VAPID_PUBLIC_KEY-এর সাথে মিলবে)')
on conflict (key) do nothing;

-- ---------------------------------------------------------------- 2. Allow 'tournament' & 'challenge' notification kinds
do $$
declare c text;
begin
  for c in
    select conname from pg_constraint
    where conrelid = 'public.notifications'::regclass
      and contype = 'c'
      and pg_get_constraintdef(oid) like '%kind%'
  loop
    execute format('alter table public.notifications drop constraint %I', c);
  end loop;
end $$;

alter table public.notifications
  add constraint notifications_kind_check
  check (kind in ('admin', 'invite', 'friend', 'reward', 'event', 'offer', 'tournament', 'challenge'));

-- ---------------------------------------------------------------- 3. Include Arabic ('ar') in multi-language notifications
create or replace function public.clean_tr(p jsonb, p_fields text[], p_max int default 400) returns jsonb
language sql immutable set search_path = public as $$
  select coalesce(jsonb_object_agg(l, f), '{}') from (
    select l.key as l, jsonb_object_agg(x.key, left(btrim(x.value #>> '{}'), p_max)) as f
    from jsonb_each(case when jsonb_typeof(p) = 'object' then p else '{}' end) l
    cross join lateral jsonb_each(case when jsonb_typeof(l.value) = 'object' then l.value else '{}' end) x
    where l.key in ('en', 'hi', 'ur', 'ar') and x.key = any(p_fields) and jsonb_typeof(x.value) = 'string' and btrim(x.value #>> '{}') <> ''
    group by l.key) t
$$;

-- ---------------------------------------------------------------- 4. Browser Web Push subscriptions table
create table if not exists public.web_push_subs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  ua text,
  lang text,
  created_at timestamptz not null default now(),
  last_used_at timestamptz not null default now()
);
create index if not exists wps_user_idx on public.web_push_subs (user_id);
alter table public.web_push_subs enable row level security;

create or replace function public.set_web_push_sub(
  p_endpoint text, p_p256dh text, p_auth text, p_ua text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; ep text := btrim(coalesce(p_endpoint, ''));
begin
  p := public.me_checked();
  if ep = '' or ep not like 'https://%' or length(ep) > 2000 then
    return jsonb_build_object('ok', false, 'reason', 'bad_endpoint');
  end if;
  if length(coalesce(p_p256dh, '')) < 20 or length(coalesce(p_auth, '')) < 10 then
    return jsonb_build_object('ok', false, 'reason', 'bad_keys');
  end if;
  insert into public.web_push_subs (user_id, endpoint, p256dh, auth, ua, lang, last_used_at)
  values (p.id, ep, left(btrim(p_p256dh), 300), left(btrim(p_auth), 120), left(coalesce(p_ua, ''), 200), coalesce(p.lang, 'bn'), now())
  on conflict (endpoint) do update set
    user_id = excluded.user_id,
    p256dh = excluded.p256dh,
    auth = excluded.auth,
    ua = excluded.ua,
    lang = excluded.lang,
    last_used_at = now();
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.remove_web_push_sub(p_endpoint text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not signed in'; end if;
  if p_endpoint is null or btrim(p_endpoint) = '' then
    delete from public.web_push_subs where user_id = me;
  else
    delete from public.web_push_subs where user_id = me and endpoint = btrim(p_endpoint);
  end if;
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.set_web_push_sub(text, text, text, text) from public, anon;
grant execute on function public.set_web_push_sub(text, text, text, text) to authenticated;
revoke all on function public.remove_web_push_sub(text) from public, anon;
grant execute on function public.remove_web_push_sub(text) to authenticated;

-- ---------------------------------------------------------------- 5. Enhanced Android FCM & Browser Web Push target queries (service_role only)
drop function if exists public.admin_push_targets(text, uuid, boolean, uuid, int);
drop function if exists public.admin_push_targets(text, uuid, boolean, uuid, int, uuid);
create or replace function public.admin_push_targets(
  p_segment text, p_user uuid, p_promo boolean, p_after uuid, p_limit int default 500, p_tid uuid default null
)
returns table (id uuid, push_token text, lang text)
language sql stable security definer set search_path = public as $$
  select p.id, p.push_token, coalesce(p.lang, 'bn') from public.profiles p
  where p.push_token is not null and not p.banned
    and (not coalesce(p_promo, false) or p.push_offers)
    and (p_after is null or p.id > p_after)
    and case coalesce(p_segment, 'all')
      when 'one' then p.id = p_user
      when 'inactive3' then p.last_seen < now() - interval '3 days'
      when 'inactive7' then p.last_seen < now() - interval '7 days'
      when 'active_today' then p.last_seen >= now() - interval '24 hours'
      when 'no_play' then coalesce(p.played, 0) = 0
      when 'high_coins' then coalesce(p.coins, 0) >= 1000
      when 'low_coins' then coalesce(p.coins, 0) < 100
      when 'nobuy' then not exists (select 1 from public.purchases b where b.user_id = p.id)
      when 'buyers' then exists (select 1 from public.purchases b where b.user_id = p.id)
      when 'tourney_players' then exists (
        select 1 from public.tournament_entries te
        join public.tournaments tr on tr.id = te.tournament_id
        where te.user_id = p.id and tr.status in ('open', 'live')
      )
      when 'tourney_one' then p_tid is not null and exists (
        select 1 from public.tournament_entries te
        where te.user_id = p.id and te.tournament_id = p_tid
      )
      else true end
  order by p.id
  limit least(greatest(coalesce(p_limit, 500), 1), 1000)
$$;
revoke all on function public.admin_push_targets(text, uuid, boolean, uuid, int, uuid) from public, anon, authenticated;
grant execute on function public.admin_push_targets(text, uuid, boolean, uuid, int, uuid) to service_role;

drop function if exists public.admin_web_push_targets(text, uuid, boolean, uuid, int, uuid);
create or replace function public.admin_web_push_targets(
  p_segment text, p_user uuid, p_promo boolean, p_after uuid, p_limit int default 500, p_tid uuid default null
)
returns table (sub_id uuid, user_id uuid, endpoint text, p256dh text, auth text, lang text)
language sql stable security definer set search_path = public as $$
  select w.id, p.id, w.endpoint, w.p256dh, w.auth, coalesce(p.lang, w.lang, 'bn')
  from public.web_push_subs w
  join public.profiles p on p.id = w.user_id
  where not p.banned
    and (not coalesce(p_promo, false) or p.push_offers)
    and (p_after is null or w.id > p_after)
    and case coalesce(p_segment, 'all')
      when 'one' then p.id = p_user
      when 'inactive3' then p.last_seen < now() - interval '3 days'
      when 'inactive7' then p.last_seen < now() - interval '7 days'
      when 'active_today' then p.last_seen >= now() - interval '24 hours'
      when 'no_play' then coalesce(p.played, 0) = 0
      when 'high_coins' then coalesce(p.coins, 0) >= 1000
      when 'low_coins' then coalesce(p.coins, 0) < 100
      when 'nobuy' then not exists (select 1 from public.purchases b where b.user_id = p.id)
      when 'buyers' then exists (select 1 from public.purchases b where b.user_id = p.id)
      when 'tourney_players' then exists (
        select 1 from public.tournament_entries te
        join public.tournaments tr on tr.id = te.tournament_id
        where te.user_id = p.id and tr.status in ('open', 'live')
      )
      when 'tourney_one' then p_tid is not null and exists (
        select 1 from public.tournament_entries te
        where te.user_id = p.id and te.tournament_id = p_tid
      )
      else true end
  order by w.id
  limit least(greatest(coalesce(p_limit, 500), 1), 1000)
$$;
revoke all on function public.admin_web_push_targets(text, uuid, boolean, uuid, int, uuid) from public, anon, authenticated;
grant execute on function public.admin_web_push_targets(text, uuid, boolean, uuid, int, uuid) to service_role;

-- ---------------------------------------------------------------- 6. Admin push tracking, history & reach stats
drop function if exists public.admin_notify_push(bigint, int, int, text);
drop function if exists public.admin_notify_push(bigint, int, int, text, int, int, text);
create or replace function public.admin_notify_push(
  p_id bigint, p_sent int, p_failed int, p_segment text default null,
  p_web_sent int default 0, p_web_failed int default 0, p_channel text default 'both'
) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_check();
  update public.notifications
  set data = coalesce(data, '{}') || jsonb_build_object('push', jsonb_build_object(
    'sent', greatest(0, coalesce(p_sent, 0)),
    'failed', greatest(0, coalesce(p_failed, 0)),
    'web_sent', greatest(0, coalesce(p_web_sent, 0)),
    'web_failed', greatest(0, coalesce(p_web_failed, 0)),
    'channel', left(coalesce(p_channel, 'both'), 16),
    'segment', left(coalesce(p_segment, ''), 24)
  ))
  where id = p_id and from_user is null;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.admin_sent_history(p_limit int default 80) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_check();
  return (select coalesce(jsonb_agg(x order by x.id desc), '[]') from (
    select n.id, n.created_at, n.kind, n.title, n.body, n.user_id, p.name as to_name, p.code as to_code, n.data -> 'push' as push, n.tr
    from public.notifications n left join public.profiles p on p.id = n.user_id
    where n.from_user is null and n.kind in ('admin', 'event', 'offer', 'tournament', 'challenge')
    order by n.id desc limit greatest(1, least(coalesce(p_limit, 80), 300))) x);
end $$;

create or replace function public.admin_push_stats() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.admin_check();
  return jsonb_build_object(
    'android_tokens', (select count(*) from public.profiles where push_token is not null and not banned),
    'web_subs', (select count(*) from public.web_push_subs w join public.profiles p on p.id = w.user_id where not p.banned),
    'offers_on_android', (select count(*) from public.profiles where push_token is not null and not banned and push_offers),
    'offers_on_web', (select count(*) from public.web_push_subs w join public.profiles p on p.id = w.user_id where not p.banned and p.push_offers),
    'tourney_players', (select count(distinct te.user_id) from public.tournament_entries te join public.tournaments tr on tr.id = te.tournament_id where tr.status in ('open', 'live')),
    'inactive3', (select count(*) from public.profiles where (push_token is not null or exists (select 1 from public.web_push_subs w where w.user_id = profiles.id)) and not banned and last_seen < now() - interval '3 days'),
    'web_enabled', public.cfgb('web_push_enabled', true),
    'vapid_ready', length(btrim(coalesce((select value #>> '{}' from public.app_config where key = 'web_push_vapid_public'), ''))) > 40,
    'open_tournaments', coalesce((
      select jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'status', t.status, 'format', t.format,
        'joined', (select count(*) from public.tournament_entries te where te.tournament_id = t.id))
        order by case t.status when 'live' then 1 else 2 end, t.starts_at asc)
      from public.tournaments t where t.status in ('open', 'live')
    ), '[]'::jsonb)
  );
end $$;
