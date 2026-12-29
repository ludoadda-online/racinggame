-- Ludo Adda v117: Optional / Unlimited Round Time (0 or empty = play until win/lose, no forced round timeout)
-- Safe, idempotent migration. Run once in Supabase Dashboard -> SQL Editor.

-- ---------------------------------------------------------------- 1. Allow 0..1440 for tournaments.round_minutes (0 = unlimited)
do $$
declare c text;
begin
  select conname into c from pg_constraint
   where conrelid = 'public.tournaments'::regclass
     and contype = 'c'
     and pg_get_constraintdef(oid) ilike '%round_minutes%';
  if c is not null then
    execute 'alter table public.tournaments drop constraint ' || quote_ident(c);
  end if;
end $$;

alter table public.tournaments
  add constraint tournaments_round_minutes_check check (round_minutes between 0 and 1440),
  alter column round_minutes set default 0;

-- ---------------------------------------------------------------- 2. Allow p_round_minutes = 0 in admin_save_tournament
create or replace function public.admin_save_tournament(
  p_id uuid, p_title text, p_mode text, p_entry_fee int, p_prize_pool int,
  p_prize_split jsonb, p_max_players int, p_starts_at timestamptz, p_ends_at timestamptz, p_status text,
  p_format text default 'leaderboard', p_bracket_size int default 8, p_min_players int default 4,
  p_round_minutes int default 0, p_checkin_minutes int default 5, p_third_place boolean default true,
  p_round_timer boolean default false
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid; fmt text := case when p_format = 'knockout' then 'knockout' else 'leaderboard' end;
        bs int := case when p_bracket_size in (4, 8, 16, 32) then p_bracket_size else 8 end;
        mp int := case when fmt = 'knockout' then bs else greatest(2, p_max_players) end;
        md text := case when fmt = 'knockout' then '1v1' else p_mode end;
        rmin int := greatest(0, coalesce(p_round_minutes, 0));
begin
  perform public.admin_check();
  if md not in ('any', '1v1', '4p') then return jsonb_build_object('ok', false, 'reason', 'bad_mode'); end if;
  if p_status not in ('draft', 'open', 'live') then return jsonb_build_object('ok', false, 'reason', 'bad_status'); end if;
  if rmin < 0 or rmin > 1440 then return jsonb_build_object('ok', false, 'reason', 'bad_round_minutes'); end if;
  if p_checkin_minutes < 1 or p_checkin_minutes > 60 then return jsonb_build_object('ok', false, 'reason', 'bad_checkin_minutes'); end if;
  if p_id is null then
    insert into public.tournaments (
      title, mode, entry_fee, prize_pool, prize_split, max_players, starts_at, ends_at, status,
      format, bracket_size, min_players, round_minutes, checkin_minutes, third_place, round_timer
    ) values (
      btrim(left(p_title, 100)), md, greatest(0, p_entry_fee), greatest(0, p_prize_pool),
      coalesce(p_prize_split, '[50,30,20]'::jsonb), mp, p_starts_at, p_ends_at, p_status,
      fmt, bs, least(greatest(2, p_min_players), bs), rmin, p_checkin_minutes, coalesce(p_third_place, true), coalesce(p_round_timer, false)
    ) returning id into tid;
  else
    update public.tournaments set
      title = btrim(left(p_title, 100)), mode = md, entry_fee = greatest(0, p_entry_fee),
      prize_pool = greatest(0, p_prize_pool), prize_split = coalesce(p_prize_split, prize_split),
      max_players = mp, starts_at = p_starts_at, ends_at = p_ends_at, status = p_status,
      format = fmt, bracket_size = bs, min_players = least(greatest(2, p_min_players), bs),
      round_minutes = rmin, checkin_minutes = p_checkin_minutes, third_place = coalesce(p_third_place, true),
      round_timer = coalesce(p_round_timer, false)
    where id = p_id and status not in ('ended', 'cancelled') and bracket_locked_at is null
    returning id into tid;
  end if;
  if tid is null then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  perform public.admin_note('tournament', null, jsonb_build_object('id', tid, 'title', p_title, 'format', fmt, 'round_min', rmin, 'round_timer', coalesce(p_round_timer, false)));
  return jsonb_build_object('ok', true, 'id', tid);
end $$;

-- ---------------------------------------------------------------- 3. Generate knockout group respecting round_minutes = 0 (unlimited)
create or replace function public.generate_knockout_bracket(p_tid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; plist uuid[]; cnt int; bs int; rounds int; r int; s int; n int;
        mid uuid; prev_ids uuid[]; cur_ids uuid[]; t3_id uuid; base_t timestamptz; rs timestamptz; me timestamptz;
        p1 uuid; p2 uuid; bye_slots int; i int; m_rec record; refund_r record; refunded int := 0; rm int;
begin
  select * into t from public.tournaments where id = p_tid for update;
  if t.id is null or t.format <> 'knockout' or t.bracket_locked_at is not null then
    return jsonb_build_object('ok', false, 'reason', 'already_locked');
  end if;
  select array_agg(user_id order by random()) into plist
    from public.tournament_entries where tournament_id = t.id;
  cnt := coalesce(array_length(plist, 1), 0);
  if cnt < greatest(2, t.min_players) then
    for refund_r in select user_id, paid_fee from public.tournament_entries where tournament_id = t.id loop
      if refund_r.paid_fee > 0 then
        perform public.add_coins(refund_r.user_id, refund_r.paid_fee, 'tournament_refund', t.id::text);
        refunded := refunded + refund_r.paid_fee;
      end if;
      insert into public.notifications (user_id, kind, title, body, data)
      values (refund_r.user_id, 'admin', 'টুর্নামেন্ট বাতিল (কম প্লেয়ার)',
        t.title || '-এ পর্যাপ্ত প্লেয়ার হয়নি। ' || case when refund_r.paid_fee > 0 then refund_r.paid_fee || ' কয়েন ফেরত দেওয়া হয়েছে।' else '' end,
        jsonb_build_object('tournament', t.id));
    end loop;
    update public.tournaments set status = 'cancelled', bracket_locked_at = now() where id = t.id;
    return jsonb_build_object('ok', false, 'reason', 'too_few_players', 'refunded', refunded);
  end if;

  bs := 4;
  while bs < cnt and bs < t.bracket_size loop bs := bs * 2; end loop;
  rounds := ceil(ln(bs) / ln(2))::int;
  base_t := greatest(now(), t.starts_at);
  rm := greatest(0, coalesce(t.round_minutes, 0));

  if t.third_place and bs >= 4 then
    rs := case when rm > 0 then base_t + make_interval(mins => (rounds - 1) * rm) else null end;
    me := case when rm > 0 and rs is not null then rs + make_interval(mins => rm) else null end;
    insert into public.tournament_matches (tournament_id, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at)
    values (t.id, -1, 1, public.make_tourney_code(), 'pending', rs,
            case when rs is not null then rs + make_interval(mins => t.checkin_minutes) else null end, me)
    returning id into t3_id;
  end if;

  prev_ids := array[]::uuid[];
  for r in reverse rounds..1 loop
    n := (bs / (2 ^ r))::int;
    rs := case when r = 1 then base_t when rm > 0 then base_t + make_interval(mins => (r - 1) * rm) else null end;
    me := case when rm > 0 and rs is not null then rs + make_interval(mins => rm) else null end;
    cur_ids := array[]::uuid[];
    for s in 1..n loop
      insert into public.tournament_matches (
        tournament_id, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at,
        next_match_id, next_slot, loser_match_id, loser_slot
      ) values (
        t.id, r, s, public.make_tourney_code(), 'pending', rs,
        case when rs is not null then rs + make_interval(mins => t.checkin_minutes) else null end, me,
        case when r < rounds then prev_ids[((s + 1) / 2)] else null end,
        case when r < rounds then (case when (s % 2) = 1 then 1 else 2 end) else null end,
        case when r = rounds - 1 and t3_id is not null then t3_id else null end,
        case when r = rounds - 1 and t3_id is not null then s else null end
      ) returning id into mid;
      cur_ids := array_append(cur_ids, mid);
    end loop;
    prev_ids := cur_ids;
  end loop;

  n := bs / 2;
  bye_slots := bs - cnt;
  for s in 1..n loop
    p1 := plist[s];
    p2 := case when s + n <= cnt then plist[s + n] else null end;
    mid := prev_ids[s];
    update public.tournament_matches set p1_uid = p1, p2_uid = p2 where id = mid;
    if p1 is not null and p2 is not null then
      update public.tournament_matches set status = 'checkin' where id = mid;
      insert into public.notifications (user_id, kind, title, body, data) values
        (p1, 'reward', '🔥 টুর্নামেন্ট শুরু হয়েছে!', t.title || '-এ তোমার ১ম রাউন্ড ম্যাচ তৈরি! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', mid)),
        (p2, 'reward', '🔥 টুর্নামেন্ট শুরু হয়েছে!', t.title || '-এ তোমার ১ম রাউন্ড ম্যাচ তৈরি! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', mid));
    elsif p1 is not null and p2 is null then
      perform public.advance_knockout_winner(mid, p1, null, 'bye', 'auto_bye');
    end if;
  end loop;

  update public.tournaments set
    status = 'live',
    current_round = 1,
    bracket_locked_at = now(),
    ends_at = case when rm > 0 then greatest(ends_at, base_t + make_interval(mins => rounds * rm)) else ends_at end
  where id = t.id;
  return jsonb_build_object('ok', true, 'players', cnt, 'bracket_size', bs, 'rounds', rounds);
end $$;

-- ---------------------------------------------------------------- 4. Advance winner respecting round_minutes = 0 (ends_at = null)
create or replace function public.advance_knockout_winner(
  p_match_id uuid, p_winner_uid uuid, p_loser_uid uuid, p_status text, p_note text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; t public.tournaments; nm public.tournament_matches; lm public.tournament_matches;
        pending_cnt int; open_feeders int; ns timestamptz; rm int;
begin
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null or m.status in ('done', 'walkover', 'bye', 'double_no_show') then return; end if;
  select * into t from public.tournaments where id = m.tournament_id;
  rm := greatest(0, coalesce(t.round_minutes, 0));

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
          ends_at = case when rm > 0 then ns + make_interval(mins => rm) else null end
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
          ends_at = case when rm > 0 then ns + make_interval(mins => rm) else null end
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

  select count(*) into pending_cnt from public.tournament_matches
    where tournament_id = t.id and status in ('pending', 'checkin', 'playing');
  if pending_cnt = 0 then
    perform public.finalize_knockout_tournament(t.id);
  end if;
end $$;

-- ---------------------------------------------------------------- 5. Sync sweep also respects round_minutes = 0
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
