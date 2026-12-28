-- Ludo Adda v100: Daily Challenges & Leaderboard Tournament System (Full Admin Control)
-- Safe, idempotent migration. Existing profiles, coins, inventory, rooms & events are untouched.
-- Run once in Supabase Dashboard -> SQL Editor.

-- ---------------------------------------------------------------- 1. Config toggles
insert into public.app_config (key, value, note) values
  ('challenges_enabled', 'true', 'ডেইলি চ্যালেঞ্জ সিস্টেম চালু'),
  ('tournaments_enabled', 'true', 'টুর্নামেন্ট সিস্টেম চালু')
on conflict (key) do nothing;

-- ---------------------------------------------------------------- 2. Daily Challenges tables
create table if not exists public.daily_challenges (
  id text primary key check (id ~ '^[a-z0-9_]{2,28}$'),
  title text not null,
  kind text not null check (kind in ('play_games', 'win_online', 'captures', 'roll_sixes')),
  target int not null check (target between 1 and 1000),
  reward_coins int not null default 0 check (reward_coins between 0 and 100000),
  reward_xp int not null default 0 check (reward_xp between 0 and 10000),
  active boolean not null default true,
  sort int not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.daily_challenge_progress (
  user_id uuid not null references public.profiles on delete cascade,
  day date not null default public.today_bd(),
  challenge_id text not null references public.daily_challenges on delete cascade,
  progress int not null default 0,
  claimed_at timestamptz,
  primary key (user_id, day, challenge_id)
);

alter table public.daily_challenges enable row level security;
alter table public.daily_challenge_progress enable row level security;

insert into public.daily_challenges (id, title, kind, target, reward_coins, reward_xp, sort) values
  ('play_1', '১টি খেলা খেলো',       'play_games', 1,  30,  15, 1),
  ('win_3',  '৩টি অনলাইন জয়',     'win_online', 3,  100, 50, 2),
  ('cap_5',  '৫টি গুটি কাটো',       'captures',   5,  80,  35, 3),
  ('six_10', '১০টি ছক্কা তোলো',     'roll_sixes', 10, 60,  25, 4)
on conflict (id) do nothing;

-- ---------------------------------------------------------------- 3. Tournament tables
create table if not exists public.tournaments (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  mode text not null default 'any' check (mode in ('any', '1v1', '4p')),
  entry_fee int not null default 0 check (entry_fee between 0 and 100000),
  prize_pool int not null default 0 check (prize_pool between 0 and 10000000),
  prize_split jsonb not null default '[50,30,20]'::jsonb,
  max_players int not null default 32 check (max_players between 2 and 1000),
  starts_at timestamptz not null default now(),
  ends_at timestamptz not null default (now() + interval '24 hours'),
  status text not null default 'draft' check (status in ('draft', 'open', 'live', 'ended', 'cancelled')),
  created_at timestamptz not null default now()
);

create table if not exists public.tournament_entries (
  tournament_id uuid not null references public.tournaments on delete cascade,
  user_id uuid not null references public.profiles on delete cascade,
  score int not null default 0,
  wins int not null default 0,
  played int not null default 0,
  paid_fee int not null default 0,
  prize_won int not null default 0,
  rank int,
  joined_at timestamptz not null default now(),
  primary key (tournament_id, user_id)
);

create index if not exists tournament_entries_score on public.tournament_entries (tournament_id, score desc, wins desc, joined_at asc);
alter table public.tournaments enable row level security;
alter table public.tournament_entries enable row level security;

-- ---------------------------------------------------------------- 4. Player RPCs: Daily Challenges
create or replace function public.daily_challenges_list() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); d date := public.today_bd();
begin
  if me is null then raise exception 'not signed in'; end if;
  return jsonb_build_object(
    'ok', true,
    'on', public.cfgb('challenges_enabled', true),
    'day', d,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id,
        'title', c.title,
        'kind', c.kind,
        'target', c.target,
        'reward_coins', c.reward_coins,
        'reward_xp', c.reward_xp,
        'progress', least(c.target, coalesce(pr.progress, 0)),
        'done', coalesce(pr.progress, 0) >= c.target,
        'claimed', pr.claimed_at is not null
      ) order by c.sort, c.id)
      from public.daily_challenges c
      left join public.daily_challenge_progress pr
        on pr.user_id = me and pr.day = d and pr.challenge_id = c.id
      where c.active
    ), '[]'::jsonb)
  );
end $$;

create or replace function public.claim_daily_challenge(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; c public.daily_challenges; pr public.daily_challenge_progress;
        d date := public.today_bd(); bal bigint;
begin
  p := public.me_checked();
  if not public.cfgb('challenges_enabled', true) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  select * into c from public.daily_challenges where id = p_id and active;
  if c.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  select * into pr from public.daily_challenge_progress
    where user_id = p.id and day = d and challenge_id = c.id for update;
  if pr.user_id is null or pr.progress < c.target then
    return jsonb_build_object('ok', false, 'reason', 'incomplete');
  end if;
  if pr.claimed_at is not null then
    return jsonb_build_object('ok', false, 'reason', 'claimed');
  end if;
  update public.daily_challenge_progress set claimed_at = now()
    where user_id = p.id and day = d and challenge_id = c.id;
  if c.reward_coins > 0 then
    bal := public.add_coins(p.id, c.reward_coins, 'challenge', c.id || ':' || d::text);
  else
    bal := p.coins;
  end if;
  if c.reward_xp > 0 then
    update public.profiles set xp = xp + c.reward_xp where id = p.id;
  end if;
  return jsonb_build_object('ok', true, 'coins', bal, 'reward_coins', c.reward_coins, 'reward_xp', c.reward_xp);
end $$;

-- ---------------------------------------------------------------- 5. Player RPCs: Tournaments
create or replace function public.tournaments_list() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not signed in'; end if;
  return jsonb_build_object(
    'ok', true,
    'on', public.cfgb('tournaments_enabled', true),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id,
        'title', t.title,
        'mode', t.mode,
        'entry_fee', t.entry_fee,
        'prize_pool', t.prize_pool,
        'prize_split', t.prize_split,
        'max_players', t.max_players,
        'starts_at', t.starts_at,
        'ends_at', t.ends_at,
        'status', t.status,
        'joined_count', (select count(*) from public.tournament_entries e where e.tournament_id = t.id),
        'my_entry', (
          select jsonb_build_object('score', e.score, 'wins', e.wins, 'played', e.played, 'prize_won', e.prize_won, 'rank', e.rank)
          from public.tournament_entries e where e.tournament_id = t.id and e.user_id = me
        ),
        'leaders', coalesce((
          select jsonb_agg(jsonb_build_object(
            'name', p.name, 'avatar', p.avatar, 'score', e.score, 'wins', e.wins, 'played', e.played, 'rank', e.rank, 'prize_won', e.prize_won
          ) order by coalesce(e.rank, 9999), e.score desc, e.wins desc, e.joined_at asc)
          from (
            select * from public.tournament_entries e2
            where e2.tournament_id = t.id
            order by coalesce(e2.rank, 9999), e2.score desc, e2.wins desc, e2.joined_at asc
            limit 10
          ) e
          join public.profiles p on p.id = e.user_id
        ), '[]'::jsonb)
      ) order by case t.status when 'live' then 1 when 'open' then 2 when 'ended' then 3 else 4 end, t.starts_at desc)
      from public.tournaments t
      where t.status in ('open', 'live', 'ended')
    ), '[]'::jsonb)
  );
end $$;

create or replace function public.join_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; t public.tournaments; cnt int; bal bigint;
begin
  p := public.me_checked();
  if not public.cfgb('tournaments_enabled', true) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  select * into t from public.tournaments where id = p_id for update;
  if t.id is null or t.status not in ('open', 'live') then return jsonb_build_object('ok', false, 'reason', 'closed'); end if;
  if now() > t.ends_at then return jsonb_build_object('ok', false, 'reason', 'ended'); end if;
  if exists (select 1 from public.tournament_entries where tournament_id = t.id and user_id = p.id) then
    return jsonb_build_object('ok', false, 'reason', 'joined');
  end if;
  select count(*) into cnt from public.tournament_entries where tournament_id = t.id;
  if cnt >= t.max_players then return jsonb_build_object('ok', false, 'reason', 'full'); end if;
  if p.coins < t.entry_fee then return jsonb_build_object('ok', false, 'reason', 'coins', 'need', t.entry_fee - p.coins); end if;
  if t.entry_fee > 0 then
    bal := public.add_coins(p.id, -t.entry_fee, 'tournament_entry', t.id::text);
  else
    bal := p.coins;
  end if;
  insert into public.tournament_entries (tournament_id, user_id, paid_fee) values (t.id, p.id, t.entry_fee);
  return jsonb_build_object('ok', true, 'coins', bal);
end $$;

create or replace function public.leave_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; t public.tournaments; e public.tournament_entries; bal bigint;
begin
  p := public.me_checked();
  select * into t from public.tournaments where id = p_id for update;
  if t.id is null or t.status <> 'open' then return jsonb_build_object('ok', false, 'reason', 'cannot_leave'); end if;
  select * into e from public.tournament_entries where tournament_id = t.id and user_id = p.id;
  if e.user_id is null then return jsonb_build_object('ok', false, 'reason', 'not_joined'); end if;
  delete from public.tournament_entries where tournament_id = t.id and user_id = p.id;
  if e.paid_fee > 0 then
    bal := public.add_coins(p.id, e.paid_fee, 'tournament_refund', t.id::text);
  else
    bal := p.coins;
  end if;
  return jsonb_build_object('ok', true, 'coins', bal);
end $$;

-- ---------------------------------------------------------------- 6. Hook progress tracking into report_game (backwards-compatible)
drop function if exists public.report_game(text, text, boolean, int, int);
create or replace function public.report_game(p_room text, p_mode text, p_won boolean, p_captures int, p_homes int, p_sixes int default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; r public.rooms; base numeric; reward int; gain_xp int; ev record; bal bigint; online boolean := p_mode = 'online'; day_count int; pays boolean;
  capped boolean; streak int; cwins int; s_bonus int := 0; c_bonus int := 0; l_bonus int := 0; new_lv int; paid_lv int;
  caps_n int := least(greatest(coalesce(p_captures, 0), 0), 12);
  sixes_n int := least(greatest(coalesce(p_sixes, 0), 0), 40);
  d date := public.today_bd();
begin
  p := public.me_checked();
  day_count := case when p.game_day = d then p.game_count else 0 end;
  if online then
    select * into r from public.rooms where code = upper(p_room);
    if r.code is null or r.started_at is null or now() - r.started_at < make_interval(secs => public.cfgn('min_online_sec', 120))
       or not (r.players @> jsonb_build_array(jsonb_build_object('uid', p.id::text)))
       or jsonb_array_length(coalesce(r.players, '[]'::jsonb)) < 2 then
      online := false;
    elsif r.state->>'phase' = 'over' and r.state ? 'winnerTeam' then
      select (r.state->'teams'->>(x->>'color'))::int = (r.state->>'winnerTeam')::int into p_won
        from jsonb_array_elements(r.players) x where x->>'uid' = p.id::text limit 1;
      p_won := coalesce(p_won, false);
    end if;
  end if;
  pays := online or not public.cfgb('coins_online_only', true);
  if pays and p.last_game is not null and now() - p.last_game < interval '45 seconds' then
    return jsonb_build_object('ok', false, 'reason', 'too_fast', 'coins', p.coins);
  end if;
  select * into ev from public.event_now();
  base := public.cfgn('play_coins', 10)
        + case when p_won then public.cfgn('win_coins', 40) else 0 end
        + caps_n * public.cfgn('capture_coins', 5)
        + least(greatest(coalesce(p_homes, 0), 0), 8) * public.cfgn('home_coins', 2);
  if not pays then base := 0; elsif not online then base := base * public.cfgn('offline_factor', 0.5); end if;
  capped := pays and day_count >= public.cfgn('games_per_day', 40);
  reward := case when not pays or capped then 0 else round(base * ev.multiplier)::int end;
  gain_xp := 20 + case when p_won then 50 else 0 end + caps_n * 5;

  streak := case when not pays then p.win_streak when p_won then p.win_streak + 1 else 0 end;
  cwins := case when p.cday = d then p.cday_wins else 0 end;
  if pays and p_won then cwins := cwins + 1; end if;
  if pays and not capped then
    if p_won and streak >= public.cfgn('streak_min', 3) then s_bonus := round(public.cfgn('streak_bonus', 20) * ev.multiplier)::int; end if;
    if p_won and cwins = public.cfgn('challenge_wins', 3) then c_bonus := public.cfgn('challenge_coins', 100)::int; end if;
  end if;
  new_lv := public.level_of(p.xp + gain_xp);
  paid_lv := greatest(p.level_paid, 1);
  if new_lv > paid_lv then
    if pays and not capped then l_bonus := least(new_lv - paid_lv, 5) * public.cfgn('level_reward', 50)::int; end if;
    paid_lv := new_lv;
  end if;

  update public.profiles set played = played + 1, won = won + (case when p_won then 1 else 0 end), xp = profiles.xp + gain_xp,
    last_game = case when pays then now() else profiles.last_game end, game_day = d, game_count = day_count + (case when pays then 1 else 0 end),
    win_streak = streak, cday = d, cday_wins = cwins, level_paid = paid_lv where id = p.id;
  insert into public.plays (user_id, online, won) values (p.id, online, coalesce(p_won, false));
  bal := case when reward > 0 then public.add_coins(p.id, reward, 'game', p_mode || coalesce(':' || upper(p_room), '')) else p.coins end;
  if s_bonus > 0 then bal := public.add_coins(p.id, s_bonus, 'streak', streak::text); end if;
  if c_bonus > 0 then bal := public.add_coins(p.id, c_bonus, 'challenge', d::text); end if;
  if l_bonus > 0 then bal := public.add_coins(p.id, l_bonus, 'level', new_lv::text); end if;

  -- v100: update Daily Challenges progress
  if public.cfgb('challenges_enabled', true) then
    insert into public.daily_challenge_progress (user_id, day, challenge_id, progress)
    select p.id, d, c.id,
      case c.kind
        when 'play_games' then 1
        when 'win_online' then case when online and p_won then 1 else 0 end
        when 'captures'   then caps_n
        when 'roll_sixes' then sixes_n
        else 0
      end
    from public.daily_challenges c
    where c.active and (
      c.kind = 'play_games'
      or (c.kind = 'win_online' and online and p_won)
      or (c.kind = 'captures' and caps_n > 0)
      or (c.kind = 'roll_sixes' and sixes_n > 0)
    )
    on conflict (user_id, day, challenge_id)
    do update set progress = public.daily_challenge_progress.progress + excluded.progress;
  end if;

  -- v100: update Tournament Leaderboard entries for active live tournaments
  if online and public.cfgb('tournaments_enabled', true) then
    update public.tournament_entries e
    set played = e.played + 1,
        wins = e.wins + (case when p_won then 1 else 0 end),
        score = e.score + 1 + (case when p_won then 3 else 0 end)
    from public.tournaments t
    where e.tournament_id = t.id
      and e.user_id = p.id
      and t.status = 'live'
      and now() between t.starts_at and t.ends_at;
  end if;

  return jsonb_build_object('ok', true, 'reward', reward, 'xp', gain_xp, 'coins', bal, 'online', online, 'pays', pays, 'capped', capped, 'event', ev.title,
    'streak', streak, 'streak_bonus', s_bonus, 'challenge', jsonb_build_object('wins', cwins, 'target', public.cfgn('challenge_wins', 3), 'coins', c_bonus),
    'level', new_lv, 'level_bonus', l_bonus);
end $$;

-- ---------------------------------------------------------------- 7. Admin RPCs: Daily Challenges
create or replace function public.admin_list_challenges() returns jsonb
language plpgsql security definer set search_path = public as $$
declare d date := public.today_bd();
begin
  perform public.admin_check();
  return jsonb_build_object(
    'enabled', public.cfgb('challenges_enabled', true),
    'day', d,
    'today_claimed', (select count(*) from public.daily_challenge_progress where day = d and claimed_at is not null),
    'today_coins', coalesce((
      select sum(c.reward_coins)
      from public.daily_challenge_progress pr
      join public.daily_challenges c on c.id = pr.challenge_id
      where pr.day = d and pr.claimed_at is not null
    ), 0),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id, 'title', c.title, 'kind', c.kind, 'target', c.target,
        'reward_coins', c.reward_coins, 'reward_xp', c.reward_xp, 'active', c.active, 'sort', c.sort,
        'done_today', (select count(*) from public.daily_challenge_progress pr where pr.day = d and pr.challenge_id = c.id and pr.progress >= c.target),
        'claimed_today', (select count(*) from public.daily_challenge_progress pr where pr.day = d and pr.challenge_id = c.id and pr.claimed_at is not null)
      ) order by c.sort, c.id)
      from public.daily_challenges c
    ), '[]'::jsonb)
  );
end $$;

create or replace function public.admin_save_challenge(
  p_id text, p_title text, p_kind text, p_target int, p_reward_coins int, p_reward_xp int, p_active boolean, p_sort int default 0
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare cid text := lower(btrim(coalesce(p_id, '')));
begin
  perform public.admin_check();
  if cid !~ '^[a-z0-9_]{2,28}$' then return jsonb_build_object('ok', false, 'reason', 'bad_id'); end if;
  if p_kind not in ('play_games', 'win_online', 'captures', 'roll_sixes') then return jsonb_build_object('ok', false, 'reason', 'bad_kind'); end if;
  if p_target is null or p_target < 1 or p_target > 1000 then return jsonb_build_object('ok', false, 'reason', 'bad_target'); end if;
  if p_reward_coins is null or p_reward_coins < 0 or p_reward_coins > 100000 then return jsonb_build_object('ok', false, 'reason', 'bad_coins'); end if;
  insert into public.daily_challenges (id, title, kind, target, reward_coins, reward_xp, active, sort)
  values (cid, btrim(left(p_title, 80)), p_kind, p_target, p_reward_coins, greatest(0, coalesce(p_reward_xp, 0)), coalesce(p_active, true), coalesce(p_sort, 0))
  on conflict (id) do update set
    title = excluded.title,
    kind = excluded.kind,
    target = excluded.target,
    reward_coins = excluded.reward_coins,
    reward_xp = excluded.reward_xp,
    active = excluded.active,
    sort = excluded.sort;
  perform public.admin_note('challenge', null, jsonb_build_object('id', cid, 'coins', p_reward_coins, 'target', p_target));
  return jsonb_build_object('ok', true, 'id', cid);
end $$;

create or replace function public.admin_delete_challenge(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_check();
  delete from public.daily_challenges where id = p_id;
  perform public.admin_note('challenge_del', null, jsonb_build_object('id', p_id));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- 8. Admin RPCs: Tournaments
create or replace function public.admin_list_tournaments() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_check();
  return jsonb_build_object(
    'enabled', public.cfgb('tournaments_enabled', true),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id, 'title', t.title, 'mode', t.mode, 'entry_fee', t.entry_fee,
        'prize_pool', t.prize_pool, 'prize_split', t.prize_split, 'max_players', t.max_players,
        'starts_at', t.starts_at, 'ends_at', t.ends_at, 'status', t.status,
        'joined_count', (select count(*) from public.tournament_entries e where e.tournament_id = t.id),
        'fees_collected', coalesce((select sum(e.paid_fee) from public.tournament_entries e where e.tournament_id = t.id), 0),
        'leaders', coalesce((
          select jsonb_agg(jsonb_build_object(
            'user_id', e.user_id, 'name', p.name, 'score', e.score, 'wins', e.wins, 'played', e.played, 'paid_fee', e.paid_fee, 'prize_won', e.prize_won, 'rank', e.rank
          ) order by coalesce(e.rank, 9999), e.score desc, e.wins desc, e.joined_at asc)
          from (
            select * from public.tournament_entries e2
            where e2.tournament_id = t.id
            order by coalesce(e2.rank, 9999), e2.score desc, e2.wins desc, e2.joined_at asc
            limit 20
          ) e
          join public.profiles p on p.id = e.user_id
        ), '[]'::jsonb)
      ) order by t.created_at desc)
      from public.tournaments t
    ), '[]'::jsonb)
  );
end $$;

create or replace function public.admin_save_tournament(
  p_id uuid, p_title text, p_mode text, p_entry_fee int, p_prize_pool int,
  p_prize_split jsonb, p_max_players int, p_starts_at timestamptz, p_ends_at timestamptz, p_status text
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid;
begin
  perform public.admin_check();
  if p_mode not in ('any', '1v1', '4p') then return jsonb_build_object('ok', false, 'reason', 'bad_mode'); end if;
  if p_status not in ('draft', 'open', 'live') then return jsonb_build_object('ok', false, 'reason', 'bad_status'); end if;
  if p_id is null then
    insert into public.tournaments (title, mode, entry_fee, prize_pool, prize_split, max_players, starts_at, ends_at, status)
    values (btrim(left(p_title, 100)), p_mode, greatest(0, p_entry_fee), greatest(0, p_prize_pool),
            coalesce(p_prize_split, '[50,30,20]'::jsonb), greatest(2, p_max_players), p_starts_at, p_ends_at, p_status)
    returning id into tid;
  else
    update public.tournaments set
      title = btrim(left(p_title, 100)), mode = p_mode, entry_fee = greatest(0, p_entry_fee),
      prize_pool = greatest(0, p_prize_pool), prize_split = coalesce(p_prize_split, prize_split),
      max_players = greatest(2, p_max_players), starts_at = p_starts_at, ends_at = p_ends_at, status = p_status
    where id = p_id and status not in ('ended', 'cancelled')
    returning id into tid;
  end if;
  if tid is null then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  perform public.admin_note('tournament', null, jsonb_build_object('id', tid, 'title', p_title, 'prize', p_prize_pool));
  return jsonb_build_object('ok', true, 'id', tid);
end $$;

create or replace function public.admin_set_tournament_status(p_id uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_check();
  if p_status not in ('draft', 'open', 'live') then return jsonb_build_object('ok', false, 'reason', 'bad_status'); end if;
  update public.tournaments set status = p_status where id = p_id and status not in ('ended', 'cancelled');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_finish_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; r record; rk int := 0; pct numeric; prize int; paid_total int := 0;
begin
  perform public.admin_check();
  select * into t from public.tournaments where id = p_id for update;
  if t.id is null or t.status in ('ended', 'cancelled') then
    return jsonb_build_object('ok', false, 'reason', 'already_closed');
  end if;
  for r in
    select user_id from public.tournament_entries
    where tournament_id = t.id
    order by score desc, wins desc, joined_at asc
  loop
    rk := rk + 1;
    pct := coalesce((t.prize_split->>(rk - 1))::numeric, 0);
    prize := case when pct > 0 and t.prize_pool > 0 then floor(t.prize_pool * pct / 100)::int else 0 end;
    update public.tournament_entries set rank = rk, prize_won = prize
      where tournament_id = t.id and user_id = r.user_id;
    if prize > 0 then
      perform public.add_coins(r.user_id, prize, 'tournament_prize', t.id::text || ':r' || rk);
      paid_total := paid_total + prize;
      insert into public.notifications (user_id, kind, title, body, data)
      values (r.user_id, 'reward', '🏆 টুর্নামেন্টে জিতেছ!',
        t.title || '-এ তুমি ' || rk || 'তম হয়েছ! পুরস্কার: ' || prize || ' কয়েন।',
        jsonb_build_object('tournament', t.id, 'rank', rk, 'prize', prize));
    end if;
  end loop;
  update public.tournaments set status = 'ended', ends_at = least(ends_at, now()) where id = t.id;
  perform public.admin_note('tournament_end', null, jsonb_build_object('id', t.id, 'paid', paid_total, 'players', rk));
  return jsonb_build_object('ok', true, 'players', rk, 'paid_total', paid_total);
end $$;

create or replace function public.admin_cancel_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; r record; refunded int := 0;
begin
  perform public.admin_check();
  select * into t from public.tournaments where id = p_id for update;
  if t.id is null or t.status in ('ended', 'cancelled') then
    return jsonb_build_object('ok', false, 'reason', 'already_closed');
  end if;
  for r in select user_id, paid_fee from public.tournament_entries where tournament_id = t.id loop
    if r.paid_fee > 0 then
      perform public.add_coins(r.user_id, r.paid_fee, 'tournament_refund', t.id::text);
      refunded := refunded + r.paid_fee;
    end if;
    insert into public.notifications (user_id, kind, title, body, data)
    values (r.user_id, 'admin', 'টুর্নামেন্ট বাতিল হয়েছে',
      t.title || ' বাতিল করা হয়েছে। ' || case when r.paid_fee > 0 then r.paid_fee || ' কয়েন ফেরত দেওয়া হয়েছে।' else '' end,
      jsonb_build_object('tournament', t.id));
  end loop;
  update public.tournaments set status = 'cancelled' where id = t.id;
  perform public.admin_note('tournament_cancel', null, jsonb_build_object('id', t.id, 'refunded', refunded));
  return jsonb_build_object('ok', true, 'refunded', refunded);
end $$;
