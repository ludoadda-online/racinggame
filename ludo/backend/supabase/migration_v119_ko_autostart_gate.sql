-- Ludo Adda v119: Scheduled Pre-Start Gate + Tournament Room Auto-Start Support
-- Safe, idempotent migration. Runs via Supabase Management API (ludo-db.yml) or SQL Editor.

-- ---------------------------------------------------------------- 1. Update knockout_checkin: return starts_at + server_now, never flip to 'playing' before starts_at
create or replace function public.knockout_checkin(p_match_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; m public.tournament_matches; t public.tournaments;
        opp_uid uuid; opp public.profiles; role_txt text; both_r boolean; max_r int; can_play boolean;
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
  can_play := coalesce(m.starts_at, now()) <= now();
  if both_r and can_play and m.status = 'checkin' then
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
    'starts_at', m.starts_at,
    'checkin_ends_at', m.checkin_ends_at,
    'ends_at', m.ends_at,
    'server_now', now(),
    'opponent', jsonb_build_object('uid', opp_uid, 'name', coalesce(opp.name, 'প্রতিপক্ষ'), 'avatar', coalesce(opp.avatar, '🙂'))
  );
end $$;

-- ---------------------------------------------------------------- 2. Respect round_minutes = 0 inside admin_reschedule_match too
create or replace function public.admin_reschedule_match(p_match_id uuid, p_starts_at timestamptz) returns jsonb
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; t public.tournaments; rm int;
begin
  perform public.admin_check();
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null or m.status not in ('pending', 'checkin') then
    return jsonb_build_object('ok', false, 'reason', 'cannot_reschedule');
  end if;
  select * into t from public.tournaments where id = m.tournament_id;
  rm := greatest(0, coalesce(t.round_minutes, 0));
  update public.tournament_matches set
    starts_at = p_starts_at,
    checkin_ends_at = p_starts_at + make_interval(mins => t.checkin_minutes),
    ends_at = case when rm > 0 then p_starts_at + make_interval(mins => rm) else null end
  where id = m.id;
  if m.p1_uid is not null then
    insert into public.notifications (user_id, kind, title, body, data)
    values (m.p1_uid, 'admin', 'ম্যাচের সময় বদলেছে', t.title || '-এ তোমার ম্যাচের নতুন সময় নির্ধারণ করা হয়েছে।', jsonb_build_object('tournament', t.id, 'match', m.id));
  end if;
  if m.p2_uid is not null then
    insert into public.notifications (user_id, kind, title, body, data)
    values (m.p2_uid, 'admin', 'ম্যাচের সময় বদলেছে', t.title || '-এ তোমার ম্যাচের নতুন সময় নির্ধারণ করা হয়েছে।', jsonb_build_object('tournament', t.id, 'match', m.id));
  end if;
  perform public.admin_note('tm_resched', null, jsonb_build_object('match', p_match_id, 'starts_at', p_starts_at));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- 3. Update sync_tournaments: promote ready checkin matches once starts_at arrives
create or replace function public.sync_tournaments() returns void
language plpgsql security definer set search_path = public as $$
declare t record; u record; m record; r public.rooms; open_feeders int;
        w_uid uuid; l_uid uuid; p1_conn boolean; p2_conn boolean; tr_rmin int; tr_cmin int; ns timestamptz;
begin
  for t in
    update public.tournaments set status = 'live'
    where format = 'leaderboard' and status = 'open' and starts_at <= now() and ends_at > now()
    returning id, title
  loop
    for u in select user_id from public.tournament_entries where tournament_id = t.id loop
      insert into public.notifications (user_id, kind, title, body, data)
      values (u.user_id, 'reward', '🔥 টুর্নামেন্ট শুরু হয়েছে!',
        t.title || ' এখন লাইভ! অনলাইনে খেলে পয়েন্ট জমাও।',
        jsonb_build_object('tournament', t.id, 'event', 'live'));
    end loop;
  end loop;

  for t in
    select id from public.tournaments
    where format = 'leaderboard' and status in ('open', 'live') and ends_at <= now()
  loop
    perform public.finalize_tournament(t.id);
  end loop;

  for t in
    select id from public.tournaments
    where format = 'knockout' and status = 'open' and starts_at <= now() and bracket_locked_at is null
  loop
    perform public.generate_knockout_bracket(t.id);
  end loop;

  -- Promote checkin matches where both players checked in and scheduled start time has arrived
  update public.tournament_matches tm set status = 'playing'
    from public.tournaments tr
   where tr.id = tm.tournament_id
     and tr.format = 'knockout' and tr.status = 'live'
     and tm.status = 'checkin'
     and tm.p1_ready_at is not null and tm.p2_ready_at is not null
     and coalesce(tm.starts_at, now()) <= now();

  for m in
    select tm.* from public.tournament_matches tm
    join public.tournaments tr on tr.id = tm.tournament_id
    where tr.format = 'knockout' and tr.status = 'live'
      and tm.status = 'checkin' and coalesce(tm.starts_at, now()) <= now()
      and tm.checkin_ends_at is not null and tm.checkin_ends_at <= now()
    order by tm.round asc, tm.slot asc
  loop
    if m.p1_ready_at is not null and m.p2_ready_at is null then
      perform public.advance_knockout_winner(m.id, m.p1_uid, m.p2_uid, 'walkover', 'opponent_no_show');
    elsif m.p2_ready_at is not null and m.p1_ready_at is null then
      perform public.advance_knockout_winner(m.id, m.p2_uid, m.p1_uid, 'walkover', 'opponent_no_show');
    elsif m.p1_ready_at is null and m.p2_ready_at is null then
      perform public.advance_knockout_winner(m.id, null, null, 'double_no_show', 'both_no_show');
    end if;
  end loop;

  for m in
    select tm.* from public.tournament_matches tm
    join public.tournaments tr on tr.id = tm.tournament_id
    where tr.format = 'knockout' and tr.status = 'live' and tm.status = 'playing'
    order by tm.round asc, tm.slot asc
  loop
    select * into r from public.rooms where code = upper(m.room_code);
    w_uid := null; l_uid := null;

    if r.code is not null and r.state is not null and r.state->>'phase' = 'over' and (r.state ? 'winnerTeam') then
      select nullif(x->>'uid', '')::uuid into w_uid
        from jsonb_array_elements(coalesce(r.players, '[]'::jsonb)) x
        where (r.state->'teams'->>(x->>'color'))::int = (r.state->>'winnerTeam')::int
          and nullif(x->>'uid', '')::uuid in (m.p1_uid, m.p2_uid)
        limit 1;
      if w_uid is not null then
        l_uid := case when w_uid = m.p1_uid then m.p2_uid else m.p1_uid end;
        perform public.advance_knockout_winner(m.id, w_uid, l_uid, 'done', 'room_over_sync');
      end if;
    elsif r.code is not null and r.status = 'ended' and r.host in (m.p1_uid, m.p2_uid) then
      w_uid := case when r.host = m.p1_uid then m.p2_uid else m.p1_uid end;
      l_uid := r.host;
      if w_uid is not null then
        perform public.advance_knockout_winner(m.id, w_uid, l_uid, 'walkover', 'host_left_room');
      end if;
    elsif m.ends_at is not null and m.ends_at <= now() then
      select coalesce(bool_or(coalesce((x->>'connected')::boolean, false)), false) into p1_conn
        from jsonb_array_elements(coalesce(r.players, '[]'::jsonb)) x where nullif(x->>'uid', '')::uuid = m.p1_uid;
      select coalesce(bool_or(coalesce((x->>'connected')::boolean, false)), false) into p2_conn
        from jsonb_array_elements(coalesce(r.players, '[]'::jsonb)) x where nullif(x->>'uid', '')::uuid = m.p2_uid;
      if p1_conn and not p2_conn then
        w_uid := m.p1_uid; l_uid := m.p2_uid;
      elsif p2_conn and not p1_conn then
        w_uid := m.p2_uid; l_uid := m.p1_uid;
      else
        w_uid := coalesce(m.host_uid, m.p1_uid);
        l_uid := case when w_uid = m.p1_uid then m.p2_uid else m.p1_uid end;
      end if;
      if w_uid is not null then
        perform public.advance_knockout_winner(m.id, w_uid, l_uid, 'walkover', 'round_timeout');
      else
        perform public.advance_knockout_winner(m.id, null, null, 'double_no_show', 'round_timeout');
      end if;
    end if;
  end loop;

  for m in
    select tm.*, tr.round_minutes as tr_rmin, tr.checkin_minutes as tr_cmin
    from public.tournament_matches tm
    join public.tournaments tr on tr.id = tm.tournament_id
    where tr.format = 'knockout' and tr.status = 'live' and tm.status = 'pending'
    order by case when tm.round = -1 then 99 else tm.round end, tm.slot asc
  loop
    if m.round = -1 then
      select count(*) into open_feeders from public.tournament_matches
        where loser_match_id = m.id and status in ('pending', 'checkin', 'playing');
    else
      select count(*) into open_feeders from public.tournament_matches
        where next_match_id = m.id and status in ('pending', 'checkin', 'playing');
    end if;
    if open_feeders = 0 and (m.round > 1 or m.round = -1) then
      if m.p1_uid is not null and m.p2_uid is not null then
        tr_rmin := greatest(0, coalesce(m.tr_rmin, 0));
        tr_cmin := coalesce(m.tr_cmin, 5);
        ns := greatest(coalesce(m.starts_at, now()), now());
        update public.tournament_matches set
          status = 'checkin',
          starts_at = ns,
          checkin_ends_at = ns + make_interval(mins => tr_cmin),
          ends_at = case when tr_rmin > 0 then ns + make_interval(mins => tr_rmin) else null end
        where id = m.id;
      elsif m.p1_uid is not null or m.p2_uid is not null then
        perform public.advance_knockout_winner(m.id, coalesce(m.p1_uid, m.p2_uid), null, 'bye', 'opponent_absent_bye');
      else
        perform public.advance_knockout_winner(m.id, null, null, 'double_no_show', 'no_finalists');
      end if;
    end if;
  end loop;
end $$;
