-- Ludo Adda v112: Dedicated Tournament Match Arena + No Casual Coin Leak + Round Timer On/Off
-- Safe, idempotent migration. Run once in Supabase Dashboard -> SQL Editor.

-- ---------------------------------------------------------------- 1. Config & table column
insert into public.app_config (key, value, note) values
  ('ko_round_timer_on', 'false'::jsonb, 'নকআউট ম্যাচে "রাউন্ড বাকি" টাইমার চালু/বন্ধ (false = বন্ধ)'),
  ('ko_match_coins_on', 'false'::jsonb, 'নকআউট ম্যাচে সাধারণ +৫০ কয়েন দেবে কিনা (false = শুধু প্রাইজ পুল)')
on conflict (key) do nothing;

alter table public.tournaments
  add column if not exists round_timer boolean not null default false;

-- ---------------------------------------------------------------- 2. Global Round Timer Admin Toggle RPC
create or replace function public.admin_set_ko_timer(p_on boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_check();
  insert into public.app_config (key, value, note)
  values ('ko_round_timer_on', to_jsonb(coalesce(p_on, false)), 'নকআউট ম্যাচে "রাউন্ড বাকি" টাইমার চালু/বন্ধ')
  on conflict (key) do update set value = to_jsonb(coalesce(p_on, false));
  perform public.admin_note('ko_timer', null, jsonb_build_object('on', coalesce(p_on, false)));
  return jsonb_build_object('ok', true, 'on', coalesce(p_on, false));
end $$;

-- ---------------------------------------------------------------- 3. Update knockout_checkin with round, prize_pool & round_timer
create or replace function public.knockout_checkin(p_match_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; m public.tournament_matches; t public.tournaments;
        opp_uid uuid; opp public.profiles; role_txt text; both_r boolean; max_r int;
begin
  p := public.me_checked();
  perform public.sync_tournaments();
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if p.id is distinct from m.p1_uid and p.id is distinct from m.p2_uid then
    return jsonb_build_object('ok', false, 'reason', 'not_assigned');
  end if;
  if m.status not in ('checkin', 'playing') then
    return jsonb_build_object('ok', false, 'reason', 'closed', 'status', m.status);
  end if;
  select * into t from public.tournaments where id = m.tournament_id;
  select coalesce(max(round), 1) into max_r from public.tournament_matches where tournament_id = t.id and round > 0;

  update public.tournament_matches set
    p1_ready_at = case when p1_uid = p.id then coalesce(p1_ready_at, now()) else p1_ready_at end,
    p2_ready_at = case when p2_uid = p.id then coalesce(p2_ready_at, now()) else p2_ready_at end,
    host_uid = coalesce(host_uid, p.id)
  where id = m.id returning * into m;

  both_r := m.p1_ready_at is not null and m.p2_ready_at is not null;
  if both_r and m.status = 'checkin' then
    update public.tournament_matches set status = 'playing' where id = m.id returning * into m;
  end if;

  role_txt := case when m.host_uid = p.id then 'host' else 'guest' end;
  opp_uid := case when m.p1_uid = p.id then m.p2_uid else m.p1_uid end;
  select * into opp from public.profiles where id = opp_uid;

  return jsonb_build_object(
    'ok', true,
    'match_id', m.id,
    'tournament_id', t.id,
    'tournament_title', t.title,
    'prize_pool', t.prize_pool,
    'entry_fee', t.entry_fee,
    'round', m.round,
    'slot', m.slot,
    'max_round', max_r,
    'round_timer', coalesce(t.round_timer, false) or public.cfgb('ko_round_timer_on', false),
    'room_code', m.room_code,
    'role', role_txt,
    'status', m.status,
    'both_ready', both_r,
    'checkin_ends_at', m.checkin_ends_at,
    'ends_at', m.ends_at,
    'opponent', jsonb_build_object('uid', opp_uid, 'name', coalesce(opp.name, 'প্রতিপক্ষ'), 'avatar', coalesce(opp.avatar, '🙂'))
  );
end $$;

-- ---------------------------------------------------------------- 4. Update tournaments_list & admin_list_tournaments with round_timer
create or replace function public.tournaments_list() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid(); g_timer boolean;
begin
  if me is null then raise exception 'not signed in'; end if;
  perform public.sync_tournaments();
  g_timer := public.cfgb('ko_round_timer_on', false);
  return jsonb_build_object(
    'ok', true,
    'on', public.cfgb('tournaments_enabled', true),
    'ko_round_timer_on', g_timer,
    'server_now', now(),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id, 'title', t.title, 'format', t.format, 'mode', t.mode,
        'entry_fee', t.entry_fee, 'prize_pool', t.prize_pool, 'prize_split', t.prize_split,
        'max_players', t.max_players, 'bracket_size', t.bracket_size, 'min_players', t.min_players,
        'round_minutes', t.round_minutes, 'checkin_minutes', t.checkin_minutes,
        'third_place', t.third_place, 'round_timer', coalesce(t.round_timer, false) or g_timer,
        'current_round', t.current_round,
        'starts_at', t.starts_at, 'ends_at', t.ends_at, 'status', t.status,
        'bracket_locked', t.bracket_locked_at is not null,
        'joined_count', (select count(*) from public.tournament_entries e where e.tournament_id = t.id),
        'my_entry', (
          select jsonb_build_object(
            'score', e.score, 'wins', e.wins, 'played', e.played, 'prize_won', e.prize_won, 'rank', e.rank,
            'live_rank', coalesce(e.rank, (
              select count(*) + 1 from public.tournament_entries e3
              where e3.tournament_id = t.id
                and (e3.score > e.score or (e3.score = e.score and e3.wins > e.wins)
                  or (e3.score = e.score and e3.wins = e.wins and e3.joined_at < e.joined_at))
            ))
          ) from public.tournament_entries e where e.tournament_id = t.id and e.user_id = me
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
          ) e join public.profiles p on p.id = e.user_id
        ), '[]'::jsonb),
        'matches', case when t.format = 'knockout' then coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', tm.id, 'round', tm.round, 'slot', tm.slot, 'status', tm.status,
            'room_code', case when me in (tm.p1_uid, tm.p2_uid) then tm.room_code else null end,
            'p1_uid', tm.p1_uid, 'p1_name', p1.name, 'p1_avatar', p1.avatar, 'p1_ready', tm.p1_ready_at is not null,
            'p2_uid', tm.p2_uid, 'p2_name', p2.name, 'p2_avatar', p2.avatar, 'p2_ready', tm.p2_ready_at is not null,
            'winner_uid', tm.winner_uid, 'is_mine', me in (tm.p1_uid, tm.p2_uid),
            'starts_at', tm.starts_at, 'checkin_ends_at', tm.checkin_ends_at, 'ends_at', tm.ends_at
          ) order by case when tm.round = -1 then 99 else tm.round end, tm.slot)
          from public.tournament_matches tm
          left join public.profiles p1 on p1.id = tm.p1_uid
          left join public.profiles p2 on p2.id = tm.p2_uid
          where tm.tournament_id = t.id
        ), '[]'::jsonb) else '[]'::jsonb end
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

create or replace function public.admin_list_tournaments() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  perform public.admin_check();
  perform public.sync_tournaments();
  return jsonb_build_object(
    'enabled', public.cfgb('tournaments_enabled', true),
    'ko_round_timer_on', public.cfgb('ko_round_timer_on', false),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id, 'title', t.title, 'format', t.format, 'mode', t.mode,
        'entry_fee', t.entry_fee, 'prize_pool', t.prize_pool, 'prize_split', t.prize_split,
        'max_players', t.max_players, 'bracket_size', t.bracket_size, 'min_players', t.min_players,
        'round_minutes', t.round_minutes, 'checkin_minutes', t.checkin_minutes,
        'third_place', t.third_place, 'round_timer', coalesce(t.round_timer, false),
        'current_round', t.current_round, 'bracket_locked', t.bracket_locked_at is not null,
        'starts_at', t.starts_at, 'ends_at', t.ends_at, 'status', t.status,
        'joined_count', (select count(*) from public.tournament_entries e where e.tournament_id = t.id),
        'fees_collected', coalesce((select sum(e.paid_fee) from public.tournament_entries e where e.tournament_id = t.id), 0),
        'leaders', coalesce((
          select jsonb_agg(jsonb_build_object(
            'user_id', e.user_id, 'name', p.name, 'score', e.score, 'wins', e.wins, 'played', e.played, 'paid_fee', e.paid_fee, 'prize_won', e.prize_won, 'rank', e.rank
          ) order by coalesce(e.rank, 9999), e.score desc, e.wins desc, e.joined_at asc)
          from (
            select * from public.tournament_entries e2 where e2.tournament_id = t.id
            order by coalesce(e2.rank, 9999), e2.score desc, e2.wins desc, e2.joined_at asc limit 20
          ) e join public.profiles p on p.id = e.user_id
        ), '[]'::jsonb),
        'matches', case when t.format = 'knockout' then coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', tm.id, 'round', tm.round, 'slot', tm.slot, 'status', tm.status, 'room_code', tm.room_code,
            'p1_uid', tm.p1_uid, 'p1_name', p1.name, 'p1_ready', tm.p1_ready_at is not null,
            'p2_uid', tm.p2_uid, 'p2_name', p2.name, 'p2_ready', tm.p2_ready_at is not null,
            'winner_uid', tm.winner_uid, 'starts_at', tm.starts_at, 'checkin_ends_at', tm.checkin_ends_at
          ) order by case when tm.round = -1 then 99 else tm.round end, tm.slot)
          from public.tournament_matches tm
          left join public.profiles p1 on p1.id = tm.p1_uid
          left join public.profiles p2 on p2.id = tm.p2_uid
          where tm.tournament_id = t.id
        ), '[]'::jsonb) else '[]'::jsonb end
      ) order by t.created_at desc)
      from public.tournaments t
    ), '[]'::jsonb)
  );
end $$;

-- ---------------------------------------------------------------- 5. Update admin_save_tournament with p_round_timer
drop function if exists public.admin_save_tournament(uuid, text, text, int, int, jsonb, int, timestamptz, timestamptz, text, text, int, int, int, int, boolean);
create or replace function public.admin_save_tournament(
  p_id uuid, p_title text, p_mode text, p_entry_fee int, p_prize_pool int,
  p_prize_split jsonb, p_max_players int, p_starts_at timestamptz, p_ends_at timestamptz, p_status text,
  p_format text default 'leaderboard', p_bracket_size int default 8, p_min_players int default 4,
  p_round_minutes int default 30, p_checkin_minutes int default 5, p_third_place boolean default true,
  p_round_timer boolean default false
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid; fmt text := case when p_format = 'knockout' then 'knockout' else 'leaderboard' end;
        bs int := case when p_bracket_size in (4, 8, 16, 32) then p_bracket_size else 8 end;
        mp int := case when fmt = 'knockout' then bs else greatest(2, p_max_players) end;
        md text := case when fmt = 'knockout' then '1v1' else p_mode end;
begin
  perform public.admin_check();
  if md not in ('any', '1v1', '4p') then return jsonb_build_object('ok', false, 'reason', 'bad_mode'); end if;
  if p_status not in ('draft', 'open', 'live') then return jsonb_build_object('ok', false, 'reason', 'bad_status'); end if;
  if p_round_minutes < 5 or p_round_minutes > 1440 then return jsonb_build_object('ok', false, 'reason', 'bad_round_minutes'); end if;
  if p_checkin_minutes < 1 or p_checkin_minutes > 60 then return jsonb_build_object('ok', false, 'reason', 'bad_checkin_minutes'); end if;
  if p_id is null then
    insert into public.tournaments (
      title, mode, entry_fee, prize_pool, prize_split, max_players, starts_at, ends_at, status,
      format, bracket_size, min_players, round_minutes, checkin_minutes, third_place, round_timer
    ) values (
      btrim(left(p_title, 100)), md, greatest(0, p_entry_fee), greatest(0, p_prize_pool),
      coalesce(p_prize_split, '[50,30,20]'::jsonb), mp, p_starts_at, p_ends_at, p_status,
      fmt, bs, least(greatest(2, p_min_players), bs), p_round_minutes, p_checkin_minutes, coalesce(p_third_place, true), coalesce(p_round_timer, false)
    ) returning id into tid;
  else
    update public.tournaments set
      title = btrim(left(p_title, 100)), mode = md, entry_fee = greatest(0, p_entry_fee),
      prize_pool = greatest(0, p_prize_pool), prize_split = coalesce(p_prize_split, prize_split),
      max_players = mp, starts_at = p_starts_at, ends_at = p_ends_at, status = p_status,
      format = fmt, bracket_size = bs, min_players = least(greatest(2, p_min_players), bs),
      round_minutes = p_round_minutes, checkin_minutes = p_checkin_minutes, third_place = coalesce(p_third_place, true),
      round_timer = coalesce(p_round_timer, false)
    where id = p_id and status not in ('ended', 'cancelled') and bracket_locked_at is null
    returning id into tid;
  end if;
  if tid is null then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  perform public.admin_note('tournament', null, jsonb_build_object('id', tid, 'title', p_title, 'format', fmt, 'round_min', p_round_minutes, 'round_timer', coalesce(p_round_timer, false)));
  return jsonb_build_object('ok', true, 'id', tid);
end $$;

-- ---------------------------------------------------------------- 6. Skip casual +50 coins on knockout tournament rooms in report_game()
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
  is_ko_room boolean := false;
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
    if p_room is not null and length(btrim(p_room)) > 0 then
      is_ko_room := exists (select 1 from public.tournament_matches tm where upper(tm.room_code) = upper(btrim(p_room)));
    end if;
  end if;
  pays := (online or not public.cfgb('coins_online_only', true)) and (not is_ko_room or public.cfgb('ko_match_coins_on', false));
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

  if online and public.cfgb('tournaments_enabled', true) and not is_ko_room then
    for t_rec in
      update public.tournament_entries e
      set played = e.played + 1,
          wins = e.wins + (case when p_won then 1 else 0 end),
          score = e.score + pts_add
      from public.tournaments t
      where e.tournament_id = t.id
        and e.user_id = p.id
        and t.format = 'leaderboard'
        and t.status = 'live'
        and now() between t.starts_at and t.ends_at
        and (t.mode = 'any' or (t.mode = '1v1' and room_pc = 2) or (t.mode = '4p' and room_pc >= 3))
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

  return jsonb_build_object('ok', true, 'reward', reward, 'xp', gain_xp, 'coins', bal, 'online', online, 'pays', pays, 'is_tournament', is_ko_room, 'capped', capped, 'event', ev.title,
    'streak', streak, 'streak_bonus', s_bonus, 'challenge', jsonb_build_object('wins', cwins, 'target', public.cfgn('challenge_wins', 3), 'coins', c_bonus),
    'level', new_lv, 'level_bonus', l_bonus, 'tournaments', t_updates);
end $$;
