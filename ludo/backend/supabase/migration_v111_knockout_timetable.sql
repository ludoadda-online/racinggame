-- Ludo Adda v111: Knockout Check-in Fix + Anti-Stuck Bracket Progression + Match Complete Hardening
-- Safe, idempotent migration. Includes the knockout_checkin uuid fix so running this once updates everything.
-- Run once in Supabase Dashboard -> SQL Editor.

create or replace function public.advance_knockout_winner(
  p_match_id uuid, p_winner_uid uuid, p_loser_uid uuid, p_status text, p_note text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; t public.tournaments; nm public.tournament_matches; lm public.tournament_matches;
        pending_cnt int; open_feeders int; ns timestamptz;
begin
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null or m.status in ('done', 'walkover', 'bye', 'double_no_show') then return; end if;
  select * into t from public.tournaments where id = m.tournament_id;

  update public.tournament_matches
    set winner_uid = p_winner_uid, status = p_status, note = coalesce(p_note, note)
    where id = m.id;

  if p_winner_uid is not null then
    update public.tournament_entries
      set wins = wins + case when p_status in ('done', 'walkover') then 1 else 0 end,
          played = played + case when p_status = 'done' then 1 else 0 end,
          score = score + case when p_status in ('done', 'walkover') then 1 else 0 end
      where tournament_id = m.tournament_id and user_id = p_winner_uid;
  end if;
  if p_loser_uid is not null and p_status = 'done' then
    update public.tournament_entries set played = played + 1
      where tournament_id = m.tournament_id and user_id = p_loser_uid;
  end if;

  -- Place winner into next round match (or close downstream match if all feeders closed)
  if m.next_match_id is not null then
    if p_winner_uid is not null then
      update public.tournament_matches set
        p1_uid = case when m.next_slot = 1 then p_winner_uid else p1_uid end,
        p2_uid = case when m.next_slot = 2 then p_winner_uid else p2_uid end
      where id = m.next_match_id returning * into nm;
    else
      select * into nm from public.tournament_matches where id = m.next_match_id for update;
    end if;

    if nm.id is not null and nm.status = 'pending' then
      if nm.p1_uid is not null and nm.p2_uid is not null then
        ns := greatest(coalesce(nm.starts_at, now()), now());
        update public.tournament_matches set
          status = 'checkin',
          starts_at = ns,
          checkin_ends_at = ns + make_interval(mins => t.checkin_minutes),
          ends_at = ns + make_interval(mins => t.round_minutes)
        where id = nm.id;
        insert into public.notifications (user_id, kind, title, body, data)
        values
          (nm.p1_uid, 'reward', '🔥 পরের রাউন্ড প্রস্তুত!', t.title || '-এ তোমার পরের ম্যাচ তৈরি! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', nm.id)),
          (nm.p2_uid, 'reward', '🔥 পরের রাউন্ড প্রস্তুত!', t.title || '-এ তোমার পরের ম্যাচ তৈরি! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', nm.id));
        update public.tournaments set current_round = greatest(current_round, nm.round) where id = t.id;
      else
        select count(*) into open_feeders from public.tournament_matches
          where next_match_id = nm.id and status in ('pending', 'checkin', 'playing');
        if open_feeders = 0 then
          if nm.p1_uid is not null or nm.p2_uid is not null then
            perform public.advance_knockout_winner(nm.id, coalesce(nm.p1_uid, nm.p2_uid), null, 'bye', 'opponent_absent_bye');
          else
            perform public.advance_knockout_winner(nm.id, null, null, 'double_no_show', 'no_finalists');
          end if;
        end if;
      end if;
    end if;
  end if;

  -- Place loser into 3rd place match (or close it cleanly if both semifinals had no loser)
  if m.loser_match_id is not null then
    if p_loser_uid is not null then
      update public.tournament_matches set
        p1_uid = case when m.loser_slot = 1 then p_loser_uid else p1_uid end,
        p2_uid = case when m.loser_slot = 2 then p_loser_uid else p2_uid end
      where id = m.loser_match_id returning * into lm;
    else
      select * into lm from public.tournament_matches where id = m.loser_match_id for update;
    end if;

    if lm.id is not null and lm.status = 'pending' then
      if lm.p1_uid is not null and lm.p2_uid is not null then
        ns := greatest(coalesce(lm.starts_at, now()), now());
        update public.tournament_matches set
          status = 'checkin',
          starts_at = ns,
          checkin_ends_at = ns + make_interval(mins => t.checkin_minutes),
          ends_at = ns + make_interval(mins => t.round_minutes)
        where id = lm.id;
        insert into public.notifications (user_id, kind, title, body, data)
        values
          (lm.p1_uid, 'reward', '🥉 ৩য় স্থানের ম্যাচ তৈরি!', t.title || '-এ ব্রোঞ্জ ম্যাচ শুরু! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', lm.id)),
          (lm.p2_uid, 'reward', '🥉 ৩য় স্থানের ম্যাচ তৈরি!', t.title || '-এ ব্রোঞ্জ ম্যাচ শুরু! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', lm.id));
      else
        select count(*) into open_feeders from public.tournament_matches
          where loser_match_id = lm.id and status in ('pending', 'checkin', 'playing');
        if open_feeders = 0 then
          if lm.p1_uid is not null or lm.p2_uid is not null then
            perform public.advance_knockout_winner(lm.id, coalesce(lm.p1_uid, lm.p2_uid), null, 'bye', 'opponent_absent_bye');
          else
            perform public.advance_knockout_winner(lm.id, null, null, 'double_no_show', 'no_third_place');
          end if;
        end if;
      end if;
    end if;
  end if;

  -- If all matches are closed, finalize tournament & pay prizes automatically
  select count(*) into pending_cnt from public.tournament_matches
    where tournament_id = t.id and status in ('pending', 'checkin', 'playing');
  if pending_cnt = 0 then
    perform public.finalize_knockout_tournament(t.id);
  end if;
end $$;

create or replace function public.sync_tournaments() returns void
language plpgsql security definer set search_path = public as $$
declare t record; u record; m record; open_feeders int;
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
        update public.tournament_matches set status = 'checkin' where id = m.id;
      elsif m.p1_uid is not null or m.p2_uid is not null then
        perform public.advance_knockout_winner(m.id, coalesce(m.p1_uid, m.p2_uid), null, 'bye', 'opponent_absent_bye');
      else
        perform public.advance_knockout_winner(m.id, null, null, 'double_no_show', 'no_finalists');
      end if;
    end if;
  end loop;
end $$;

create or replace function public.knockout_checkin(p_match_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; m public.tournament_matches; t public.tournaments;
        opp_uid uuid; opp public.profiles; role_txt text; both_r boolean;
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
    'room_code', m.room_code,
    'role', role_txt,
    'status', m.status,
    'both_ready', both_r,
    'checkin_ends_at', m.checkin_ends_at,
    'ends_at', m.ends_at,
    'opponent', jsonb_build_object('uid', opp_uid, 'name', coalesce(opp.name, 'প্রতিপক্ষ'), 'avatar', coalesce(opp.avatar, '🙂'))
  );
end $$;

create or replace function public.knockout_complete_match(p_match_id uuid) returns jsonb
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
  if r.code is null or r.state is null or r.state->>'phase' <> 'over' or not (r.state ? 'winnerTeam') then
    return jsonb_build_object('ok', false, 'reason', 'not_finished');
  end if;
  select nullif(x->>'uid', '')::uuid into w_uid
    from jsonb_array_elements(coalesce(r.players, '[]'::jsonb)) x
    where (r.state->'teams'->>(x->>'color'))::int = (r.state->>'winnerTeam')::int
      and nullif(x->>'uid', '')::uuid in (m.p1_uid, m.p2_uid)
    limit 1;
  if w_uid is null then
    return jsonb_build_object('ok', false, 'reason', 'no_winner');
  end if;
  l_uid := case when w_uid = m.p1_uid then m.p2_uid else m.p1_uid end;
  perform public.advance_knockout_winner(m.id, w_uid, l_uid, 'done', 'verified');
  return jsonb_build_object('ok', true, 'winner_uid', w_uid, 'won', w_uid = p.id);
end $$;

-- Unstick any already-stuck pending finals/matches right away!
select public.sync_tournaments();
