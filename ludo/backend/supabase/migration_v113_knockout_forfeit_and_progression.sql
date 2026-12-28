-- Ludo Adda v113: Bulletproof Knockout Forfeit, Host/Guest Sync & Auto-Advance (Zero 00:00 / Replay Trap)
-- Safe, idempotent migration. Run once in Supabase Dashboard -> SQL Editor.

-- ---------------------------------------------------------------- 1. Preserve finished state in room_sync & allow KO participant to sync 'over' state
drop function if exists public.room_sync(text, text, text, jsonb, jsonb, int);
create or replace function public.room_sync(
  p_code text, p_mode text, p_status text, p_players jsonb, p_state jsonb, p_entry int default 0
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; r public.rooms; is_ko_player boolean := false;
begin
  p := public.me_checked();
  select * into r from public.rooms where code = upper(p_code);
  if r.code is not null and r.host <> p.id then
    is_ko_player := coalesce((p_state->>'phase') = 'over', false) and exists (
      select 1 from public.tournament_matches tm
      where upper(tm.room_code) = upper(p_code)
        and tm.status in ('checkin', 'playing')
        and (tm.p1_uid = p.id or tm.p2_uid = p.id)
    );
    if not is_ko_player then
      if r.updated_at > now() - interval '10 minutes' then return jsonb_build_object('ok', false, 'reason', 'taken'); end if;
      delete from public.rooms where code = r.code;
      r := null;
    end if;
  end if;
  if r.code is null then
    insert into public.rooms (code, host, mode, status, players, state, entry)
    values (upper(p_code), p.id, p_mode, p_status, coalesce(p_players, '[]'), p_state, greatest(coalesce(p_entry, 0), 0))
    returning * into r;
  else
    -- Never erase an already-finished board state with NULL
    update public.rooms set
      mode = coalesce(p_mode, r.mode),
      status = case when (r.state->>'phase') = 'over' then 'ended' else p_status end,
      players = coalesce(nullif(p_players, '[]'::jsonb), players),
      state = case
        when (r.state->>'phase') = 'over' then r.state
        else coalesce(p_state, state)
      end,
      entry = case when r.status = 'lobby' then greatest(coalesce(p_entry, 0), 0) else r.entry end
    where code = r.code returning * into r;
  end if;
  return jsonb_build_object('ok', true, 'closed', r.closed, 'reason', r.close_reason);
end $$;

-- ---------------------------------------------------------------- 2. Explicit Forfeit RPC when a player leaves a live KO match or KO lobby
create or replace function public.knockout_forfeit(p_match_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; m public.tournament_matches; opp_uid uuid;
begin
  p := public.me_checked();
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if p.id is distinct from m.p1_uid and p.id is distinct from m.p2_uid then
    return jsonb_build_object('ok', false, 'reason', 'not_assigned');
  end if;
  if m.status in ('done', 'walkover', 'bye', 'double_no_show') then
    return jsonb_build_object('ok', true, 'already', true, 'winner_uid', m.winner_uid, 'won', m.winner_uid = p.id, 'status', m.status);
  end if;
  opp_uid := case when m.p1_uid = p.id then m.p2_uid else m.p1_uid end;
  perform public.advance_knockout_winner(m.id, opp_uid, p.id, 'walkover', 'opponent_left');
  update public.rooms set status = 'ended' where code = upper(m.room_code) and status <> 'ended';
  return jsonb_build_object('ok', true, 'forfeited', true, 'winner_uid', opp_uid, 'won', false);
end $$;

-- ---------------------------------------------------------------- 3. Upgraded knockout_complete_match (handles Guest wins & abrupt host exit)
drop function if exists public.knockout_complete_match(uuid);
create or replace function public.knockout_complete_match(
  p_match_id uuid, p_claim_win boolean default false
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; m public.tournament_matches; r public.rooms; w_uid uuid; l_uid uuid;
begin
  p := public.me_checked();
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if p.id is distinct from m.p1_uid and p.id is distinct from m.p2_uid then
    return jsonb_build_object('ok', false, 'reason', 'not_assigned');
  end if;
  if m.status in ('done', 'walkover', 'bye', 'double_no_show') then
    return jsonb_build_object('ok', true, 'already', true, 'winner_uid', m.winner_uid, 'won', m.winner_uid = p.id, 'status', m.status);
  end if;

  select * into r from public.rooms where code = upper(m.room_code);

  -- Case A: Verified completed board state in room
  if r.code is not null and r.state is not null and r.state->>'phase' = 'over' and (r.state ? 'winnerTeam') then
    select nullif(x->>'uid', '')::uuid into w_uid
      from jsonb_array_elements(coalesce(r.players, '[]'::jsonb)) x
      where (r.state->'teams'->>(x->>'color'))::int = (r.state->>'winnerTeam')::int
        and nullif(x->>'uid', '')::uuid in (m.p1_uid, m.p2_uid)
      limit 1;
    if w_uid is not null then
      l_uid := case when w_uid = m.p1_uid then m.p2_uid else m.p1_uid end;
      perform public.advance_knockout_winner(m.id, w_uid, l_uid, 'done', 'verified');
      return jsonb_build_object('ok', true, 'winner_uid', w_uid, 'won', w_uid = p.id, 'status', 'done');
    end if;
  end if;

  -- Case B: Host closed/ended the room without finishing state -> non-host wins by walkover
  if r.code is not null and r.status = 'ended' and r.host is distinct from p.id then
    w_uid := p.id;
    l_uid := case when p.id = m.p1_uid then m.p2_uid else m.p1_uid end;
    perform public.advance_knockout_winner(m.id, w_uid, l_uid, 'walkover', 'host_left_room');
    return jsonb_build_object('ok', true, 'winner_uid', w_uid, 'won', true, 'status', 'walkover');
  end if;

  -- Case C: Active player claims verified PeerJS forfeit / hostleft / room drop
  if coalesce(p_claim_win, false) and m.status in ('checkin', 'playing') and (r.code is null or r.status = 'ended' or m.p1_uid is null or m.p2_uid is null or r.updated_at < now() - interval '20 seconds') then
    w_uid := p.id;
    l_uid := case when p.id = m.p1_uid then m.p2_uid else m.p1_uid end;
    perform public.advance_knockout_winner(m.id, w_uid, l_uid, 'walkover', 'opponent_disconnected');
    if r.code is not null then update public.rooms set status = 'ended' where code = r.code; end if;
    return jsonb_build_object('ok', true, 'winner_uid', w_uid, 'won', true, 'status', 'walkover');
  end if;

  return jsonb_build_object('ok', false, 'reason', 'not_finished');
end $$;

-- ---------------------------------------------------------------- 4. Upgraded sync_tournaments: resolve ended-room & expired-playing matches (zero 00:00 stuck state!)
create or replace function public.sync_tournaments() returns void
language plpgsql security definer set search_path = public as $$
declare t record; u record; m record; r public.rooms; open_feeders int;
        w_uid uuid; l_uid uuid; p1_conn boolean; p2_conn boolean;
begin
  -- Leaderboard open -> live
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

  -- Leaderboard open/live -> ended
  for t in
    select id from public.tournaments
    where format = 'leaderboard' and status in ('open', 'live') and ends_at <= now()
  loop
    perform public.finalize_tournament(t.id);
  end loop;

  -- Knockout open -> generate bracket at starts_at
  for t in
    select id from public.tournaments
    where format = 'knockout' and status = 'open' and starts_at <= now() and bracket_locked_at is null
  loop
    perform public.generate_knockout_bracket(t.id);
  end loop;

  -- Knockout auto walkover / double_no_show when check-in window expires
  for m in
    select tm.* from public.tournament_matches tm
    join public.tournaments tr on tr.id = tm.tournament_id
    where tr.format = 'knockout' and tr.status = 'live'
      and tm.status = 'checkin' and tm.checkin_ends_at is not null and tm.checkin_ends_at <= now()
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

  -- Knockout auto-resolve 'playing' matches whose room finished/ended OR whose round clock expired (00:00)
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
      -- Host closed/abandoned room -> non-host opponent advances
      w_uid := case when r.host = m.p1_uid then m.p2_uid else m.p1_uid end;
      l_uid := r.host;
      if w_uid is not null then
        perform public.advance_knockout_winner(m.id, w_uid, l_uid, 'walkover', 'host_left_room');
      end if;
    elsif m.ends_at is not null and m.ends_at <= now() then
      -- Round deadline reached without completion -> pick connected/ready player or higher seed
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

  -- Sweep any pending downstream matches whose feeder matches are all closed
  for m in
    select tm.* from public.tournament_matches tm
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
        update public.tournament_matches set
          status = 'checkin',
          starts_at = greatest(coalesce(starts_at, now()), now()),
          checkin_ends_at = greatest(coalesce(starts_at, now()), now()) + make_interval(mins => (select checkin_minutes from public.tournaments where id = m.tournament_id)),
          ends_at = greatest(coalesce(starts_at, now()), now()) + make_interval(mins => (select round_minutes from public.tournaments where id = m.tournament_id))
        where id = m.id;
      elsif m.p1_uid is not null or m.p2_uid is not null then
        perform public.advance_knockout_winner(m.id, coalesce(m.p1_uid, m.p2_uid), null, 'bye', 'opponent_absent_bye');
      else
        perform public.advance_knockout_winner(m.id, null, null, 'double_no_show', 'no_finalists');
      end if;
    end if;
  end loop;
end $$;

-- Immediately resolve B6K3T & unlock Round 2 (Final & 3rd Place) on the live tournament right now!
select public.sync_tournaments();
