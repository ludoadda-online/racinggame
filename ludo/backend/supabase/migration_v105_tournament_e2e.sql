-- Ludo Adda v105: Full End-to-End Tournament Automation & Mode-Aware Scoring
-- Safe, idempotent migration. Existing profiles, coins, challenges & tournament entries are preserved.
-- Run once in Supabase Dashboard -> SQL Editor.

-- ---------------------------------------------------------------- 1. Shared atomic finalize helper
create or replace function public.finalize_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; r record; rk int := 0; pct numeric; prize int; paid_total int := 0;
begin
  select * into t from public.tournaments where id = p_id for update skip locked;
  if t.id is null or t.status in ('ended', 'cancelled') then
    return jsonb_build_object('ok', false, 'reason', 'already_closed');
  end if;
  for r in
    select user_id, score from public.tournament_entries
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
    else
      insert into public.notifications (user_id, kind, title, body, data)
      values (r.user_id, 'reward', 'টুর্নামেন্ট শেষ হয়েছে',
        t.title || '-এ তোমার অবস্থান ' || rk || 'তম (' || r.score || ' প.)। পরের টুর্নামেন্টে আবার খেলো!',
        jsonb_build_object('tournament', t.id, 'rank', rk, 'prize', 0));
    end if;
  end loop;
  update public.tournaments set status = 'ended', ends_at = least(ends_at, now()) where id = t.id;
  return jsonb_build_object('ok', true, 'players', rk, 'paid_total', paid_total);
end $$;

-- ---------------------------------------------------------------- 2. Automatic open->live & live->ended sync
create or replace function public.sync_tournaments() returns void
language plpgsql security definer set search_path = public as $$
declare t record; u record;
begin
  -- Auto-start open tournaments whose starts_at has arrived (and not yet ended)
  for t in
    update public.tournaments
    set status = 'live'
    where status = 'open' and starts_at <= now() and ends_at > now()
    returning id, title
  loop
    for u in select user_id from public.tournament_entries where tournament_id = t.id loop
      insert into public.notifications (user_id, kind, title, body, data)
      values (u.user_id, 'reward', '🔥 টুর্নামেন্ট শুরু হয়েছে!',
        t.title || ' এখন লাইভ! অনলাইনে খেলে পয়েন্ট জমাও।',
        jsonb_build_object('tournament', t.id, 'event', 'live'));
    end loop;
  end loop;

  -- Auto-finish open/live tournaments whose ends_at has passed
  for t in
    select id from public.tournaments
    where status in ('open', 'live') and ends_at <= now()
  loop
    perform public.finalize_tournament(t.id);
  end loop;
end $$;

-- ---------------------------------------------------------------- 3. Player RPCs (VOLATILE so sync runs safely)
create or replace function public.tournaments_list() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not signed in'; end if;
  perform public.sync_tournaments();
  return jsonb_build_object(
    'ok', true,
    'on', public.cfgb('tournaments_enabled', true),
    'server_now', now(),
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
          select jsonb_build_object(
            'score', e.score,
            'wins', e.wins,
            'played', e.played,
            'prize_won', e.prize_won,
            'rank', e.rank,
            'live_rank', coalesce(e.rank, (
              select count(*) + 1 from public.tournament_entries e3
              where e3.tournament_id = t.id
                and (e3.score > e.score
                  or (e3.score = e.score and e3.wins > e.wins)
                  or (e3.score = e.score and e3.wins = e.wins and e3.joined_at < e.joined_at))
            ))
          )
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
      ) order by case t.status when 'live' then 1 when 'open' then 2 when 'ended' then 3 else 4 end,
                 case when t.status = 'ended' then t.ends_at else t.starts_at end desc)
      from (
        select * from public.tournaments where status in ('open', 'live')
        union all
        (select * from public.tournaments where status = 'ended' order by ends_at desc limit 6)
      ) t
    ), '[]'::jsonb)
  );
end $$;

create or replace function public.join_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; t public.tournaments; cnt int; bal bigint;
begin
  p := public.me_checked();
  perform public.sync_tournaments();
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
  return jsonb_build_object('ok', true, 'coins', bal, 'status', t.status);
end $$;

create or replace function public.leave_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; t public.tournaments; e public.tournament_entries; bal bigint;
begin
  p := public.me_checked();
  perform public.sync_tournaments();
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

-- ---------------------------------------------------------------- 4. Update report_game: sync + mode check + return tournament updates
create or replace function public.report_game(p_room text, p_mode text, p_won boolean, p_captures int, p_homes int, p_sixes int default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; r public.rooms; base numeric; reward int; gain_xp int; ev record; bal bigint; online boolean := p_mode = 'online'; day_count int; pays boolean;
  capped boolean; streak int; cwins int; s_bonus int := 0; c_bonus int := 0; l_bonus int := 0; new_lv int; paid_lv int;
  caps_n int := least(greatest(coalesce(p_captures, 0), 0), 12);
  sixes_n int := least(greatest(coalesce(p_sixes, 0), 0), 40);
  d date := public.today_bd();
  room_pc int := 0;
  pts_add int := 1 + case when coalesce(p_won, false) then 3 else 0 end;
  t_rec record;
  t_rank int;
  t_updates jsonb := '[]'::jsonb;
begin
  p := public.me_checked();
  perform public.sync_tournaments();
  day_count := case when p.game_day = d then p.game_count else 0 end;
  if online then
    select * into r from public.rooms where code = upper(p_room);
    if r.code is not null then room_pc := jsonb_array_length(coalesce(r.players, '[]'::jsonb)); end if;
    if r.code is null or r.started_at is null or now() - r.started_at < make_interval(secs => public.cfgn('min_online_sec', 120))
       or not (r.players @> jsonb_build_array(jsonb_build_object('uid', p.id::text)))
       or room_pc < 2 then
      online := false;
    elsif r.state->>'phase' = 'over' and r.state ? 'winnerTeam' then
      select (r.state->'teams'->>(x->>'color'))::int = (r.state->>'winnerTeam')::int into p_won
        from jsonb_array_elements(r.players) x where x->>'uid' = p.id::text limit 1;
      p_won := coalesce(p_won, false);
      pts_add := 1 + case when p_won then 3 else 0 end;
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

  -- Daily Challenges progress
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

  -- v105: Mode-aware Tournament Leaderboard scoring + return live feedback
  if online and public.cfgb('tournaments_enabled', true) then
    for t_rec in
      update public.tournament_entries e
      set played = e.played + 1,
          wins = e.wins + (case when p_won then 1 else 0 end),
          score = e.score + pts_add
      from public.tournaments t
      where e.tournament_id = t.id
        and e.user_id = p.id
        and t.status = 'live'
        and now() between t.starts_at and t.ends_at
        and (
          t.mode = 'any'
          or (t.mode = '1v1' and room_pc = 2)
          or (t.mode = '4p' and room_pc >= 3)
        )
      returning t.id, t.title, e.score, e.wins, e.joined_at
    loop
      select count(*) + 1 into t_rank
      from public.tournament_entries e2
      where e2.tournament_id = t_rec.id
        and (e2.score > t_rec.score
          or (e2.score = t_rec.score and e2.wins > t_rec.wins)
          or (e2.score = t_rec.score and e2.wins = t_rec.wins and e2.joined_at < t_rec.joined_at));
      t_updates := t_updates || jsonb_build_array(jsonb_build_object(
        'id', t_rec.id, 'title', t_rec.title, 'added', pts_add,
        'score', t_rec.score, 'wins', t_rec.wins, 'rank', t_rank
      ));
    end loop;
  end if;

  return jsonb_build_object('ok', true, 'reward', reward, 'xp', gain_xp, 'coins', bal, 'online', online, 'pays', pays, 'capped', capped, 'event', ev.title,
    'streak', streak, 'streak_bonus', s_bonus, 'challenge', jsonb_build_object('wins', cwins, 'target', public.cfgn('challenge_wins', 3), 'coins', c_bonus),
    'level', new_lv, 'level_bonus', l_bonus, 'tournaments', t_updates);
end $$;

-- ---------------------------------------------------------------- 5. Admin RPCs synced with shared finalize logic
create or replace function public.admin_finish_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare res jsonb;
begin
  perform public.admin_check();
  res := public.finalize_tournament(p_id);
  if coalesce((res->>'ok')::boolean, false) then
    perform public.admin_note('tournament_end', null, jsonb_build_object('id', p_id, 'paid', res->'paid_total', 'players', res->'players'));
  end if;
  return res;
end $$;

create or replace function public.admin_list_tournaments() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  perform public.admin_check();
  perform public.sync_tournaments();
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
