-- Ludo Adda v107: Professional Anti-Cheat Knockout Bracket Tournament System (A vs B)
-- Safe, idempotent migration. Existing profiles, coins, challenges & leaderboard tournaments are untouched.
-- Run once in Supabase Dashboard -> SQL Editor (after migration_v105_tournament_e2e.sql).

-- ---------------------------------------------------------------- 1. Extend tournaments table
alter table public.tournaments
  add column if not exists format text not null default 'leaderboard' check (format in ('leaderboard', 'knockout')),
  add column if not exists bracket_size int not null default 8 check (bracket_size in (4, 8, 16, 32)),
  add column if not exists min_players int not null default 4 check (min_players between 2 and 32),
  add column if not exists round_minutes int not null default 30 check (round_minutes between 5 and 1440),
  add column if not exists checkin_minutes int not null default 5 check (checkin_minutes between 1 and 60),
  add column if not exists third_place boolean not null default true,
  add column if not exists current_round int not null default 0,
  add column if not exists bracket_locked_at timestamptz;

-- ---------------------------------------------------------------- 2. Matches table (A vs B bracket)
create table if not exists public.tournament_matches (
  id uuid primary key default gen_random_uuid(),
  tournament_id uuid not null references public.tournaments on delete cascade,
  round int not null, -- 1..total_rounds, or -1 for 3rd place playoff
  slot int not null,
  p1_uid uuid references public.profiles on delete set null,
  p2_uid uuid references public.profiles on delete set null,
  p1_ready_at timestamptz,
  p2_ready_at timestamptz,
  room_code text unique,
  host_uid uuid references public.profiles on delete set null,
  winner_uid uuid references public.profiles on delete set null,
  status text not null default 'pending' check (status in ('pending','checkin','playing','done','walkover','bye','double_no_show')),
  starts_at timestamptz,
  checkin_ends_at timestamptz,
  ends_at timestamptz,
  next_match_id uuid references public.tournament_matches on delete set null,
  next_slot int check (next_slot in (1, 2)),
  loser_match_id uuid references public.tournament_matches on delete set null,
  loser_slot int check (loser_slot in (1, 2)),
  note text,
  created_at timestamptz not null default now()
);
create index if not exists tm_tid_round on public.tournament_matches (tournament_id, round, slot);
create index if not exists tm_status_time on public.tournament_matches (status, checkin_ends_at);
alter table public.tournament_matches enable row level security;

-- ---------------------------------------------------------------- 3. Unique 5-char room code generator
create or replace function public.make_tourney_code() returns text
language plpgsql security definer set search_path = public as $$
declare alpha text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; c text; i int; tries int := 0;
begin
  loop
    tries := tries + 1;
    c := '';
    for i in 1..5 loop
      c := c || substr(alpha, 1 + floor(random() * length(alpha))::int, 1);
    end loop;
    exit when not exists (select 1 from public.tournament_matches where room_code = c)
          and not exists (select 1 from public.rooms where code = c);
    if tries > 50 then raise exception 'room code exhausted'; end if;
  end loop;
  return c;
end $$;

-- ---------------------------------------------------------------- 4. Finalize knockout & auto-pay prizes
create or replace function public.finalize_knockout_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; f public.tournament_matches; t3 public.tournament_matches;
        w1 uuid; w2 uuid; w3 uuid; paid int := 0; p1 int := 0; p2 int := 0; p3 int := 0;
        pct1 numeric; pct2 numeric; pct3 numeric;
begin
  select * into t from public.tournaments where id = p_id for update skip locked;
  if t.id is null or t.status in ('ended', 'cancelled') then
    return jsonb_build_object('ok', false, 'reason', 'already_closed');
  end if;
  select * into f from public.tournament_matches
    where tournament_id = t.id and round > 0 order by round desc, slot asc limit 1;
  select * into t3 from public.tournament_matches
    where tournament_id = t.id and round = -1 limit 1;
  if f.id is not null then
    w1 := f.winner_uid;
    if w1 is not null then
      w2 := case when f.p1_uid = w1 then f.p2_uid else f.p1_uid end;
    end if;
  end if;
  if t3.id is not null then
    w3 := t3.winner_uid;
  end if;
  pct1 := coalesce((t.prize_split->>0)::numeric, 50);
  pct2 := coalesce((t.prize_split->>1)::numeric, 30);
  pct3 := coalesce((t.prize_split->>2)::numeric, 20);
  if w1 is not null then
    p1 := case when pct1 > 0 and t.prize_pool > 0 then floor(t.prize_pool * pct1 / 100)::int else 0 end;
    update public.tournament_entries set rank = 1, prize_won = p1 where tournament_id = t.id and user_id = w1;
    if p1 > 0 then
      perform public.add_coins(w1, p1, 'tournament_prize', t.id::text || ':r1');
      paid := paid + p1;
    end if;
    insert into public.notifications (user_id, kind, title, body, data)
    values (w1, 'reward', '🏆 চ্যাম্পিয়ন!',
      t.title || '-এ তুমি ১ম স্থান জিতেছ! পুরস্কার: ' || p1 || ' কয়েন।',
      jsonb_build_object('tournament', t.id, 'rank', 1, 'prize', p1));
  end if;
  if w2 is not null then
    p2 := case when pct2 > 0 and t.prize_pool > 0 then floor(t.prize_pool * pct2 / 100)::int else 0 end;
    update public.tournament_entries set rank = 2, prize_won = p2 where tournament_id = t.id and user_id = w2;
    if p2 > 0 then
      perform public.add_coins(w2, p2, 'tournament_prize', t.id::text || ':r2');
      paid := paid + p2;
    end if;
    insert into public.notifications (user_id, kind, title, body, data)
    values (w2, 'reward', '🥈 রানার-আপ!',
      t.title || '-এ তুমি ২য় স্থান জিতেছ! পুরস্কার: ' || p2 || ' কয়েন।',
      jsonb_build_object('tournament', t.id, 'rank', 2, 'prize', p2));
  end if;
  if w3 is not null then
    p3 := case when pct3 > 0 and t.prize_pool > 0 then floor(t.prize_pool * pct3 / 100)::int else 0 end;
    update public.tournament_entries set rank = 3, prize_won = p3 where tournament_id = t.id and user_id = w3;
    if p3 > 0 then
      perform public.add_coins(w3, p3, 'tournament_prize', t.id::text || ':r3');
      paid := paid + p3;
    end if;
    insert into public.notifications (user_id, kind, title, body, data)
    values (w3, 'reward', '🥉 ৩য় স্থান!',
      t.title || '-এ তুমি ৩য় স্থান জিতেছ! পুরস্কার: ' || p3 || ' কয়েন।',
      jsonb_build_object('tournament', t.id, 'rank', 3, 'prize', p3));
  end if;
  update public.tournaments set status = 'ended', ends_at = now() where id = t.id;
  return jsonb_build_object('ok', true, 'paid_total', paid, 'w1', w1, 'w2', w2, 'w3', w3);
end $$;

-- ---------------------------------------------------------------- 5. Advance winner (& loser to 3rd place)
create or replace function public.advance_knockout_winner(
  p_match_id uuid, p_winner_uid uuid, p_loser_uid uuid, p_status text, p_note text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; t public.tournaments; nm public.tournament_matches; lm public.tournament_matches;
        pending_cnt int; ns timestamptz;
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

  -- Place winner in next round match
  if m.next_match_id is not null and p_winner_uid is not null then
    update public.tournament_matches set
      p1_uid = case when m.next_slot = 1 then p_winner_uid else p1_uid end,
      p2_uid = case when m.next_slot = 2 then p_winner_uid else p2_uid end
    where id = m.next_match_id returning * into nm;
    if nm.p1_uid is not null and nm.p2_uid is not null and nm.status = 'pending' then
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
    end if;
  end if;

  -- Place loser into 3rd place match (semifinals only)
  if m.loser_match_id is not null and p_loser_uid is not null then
    update public.tournament_matches set
      p1_uid = case when m.loser_slot = 1 then p_loser_uid else p1_uid end,
      p2_uid = case when m.loser_slot = 2 then p_loser_uid else p2_uid end
    where id = m.loser_match_id returning * into lm;
    if lm.p1_uid is not null and lm.p2_uid is not null and lm.status = 'pending' then
      ns := greatest(coalesce(lm.starts_at, now()), now());
      update public.tournament_matches set
        status = 'checkin',
        starts_at = ns,
        checkin_ends_at = ns + make_interval(mins => t.checkin_minutes),
        ends_at = ns + make_interval(mins => t.round_minutes)
      where id = lm.id;
    end if;
  end if;

  -- If both Final and optional 3rd place match are closed, finalize tournament!
  select count(*) into pending_cnt from public.tournament_matches
    where tournament_id = t.id and status in ('pending', 'checkin', 'playing')
      and (round = -1 or round = (select max(round) from public.tournament_matches where tournament_id = t.id and round > 0));
  if pending_cnt = 0 then
    select count(*) into pending_cnt from public.tournament_matches
      where tournament_id = t.id and status in ('pending', 'checkin', 'playing');
    if pending_cnt = 0 then
      perform public.finalize_knockout_tournament(t.id);
    end if;
  end if;
end $$;

-- ---------------------------------------------------------------- 6. Generate official shuffled bracket
create or replace function public.generate_knockout_bracket(p_tid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; plist uuid[]; cnt int; bs int; rounds int; r int; s int; n int;
        mid uuid; prev_ids uuid[]; cur_ids uuid[]; t3_id uuid; base_t timestamptz; rs timestamptz;
        p1 uuid; p2 uuid; bye_slots int; i int; m_rec record; refund_r record; refunded int := 0;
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

  -- Optional 3rd place playoff match
  if t.third_place and bs >= 4 then
    rs := base_t + make_interval(mins => (rounds - 1) * t.round_minutes);
    insert into public.tournament_matches (tournament_id, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at)
    values (t.id, -1, 1, public.make_tourney_code(), 'pending', rs,
            rs + make_interval(mins => t.checkin_minutes), rs + make_interval(mins => t.round_minutes))
    returning id into t3_id;
  end if;

  -- Create rounds backwards (Final -> SF -> QF -> R1) so next_match_id links cleanly
  prev_ids := array[]::uuid[];
  for r in reverse rounds..1 loop
    n := (bs / (2 ^ r))::int;
    rs := base_t + make_interval(mins => (r - 1) * t.round_minutes);
    cur_ids := array[]::uuid[];
    for s in 1..n loop
      insert into public.tournament_matches (
        tournament_id, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at,
        next_match_id, next_slot, loser_match_id, loser_slot
      ) values (
        t.id, r, s, public.make_tourney_code(), 'pending', rs,
        rs + make_interval(mins => t.checkin_minutes), rs + make_interval(mins => t.round_minutes),
        case when r < rounds then prev_ids[((s + 1) / 2)] else null end,
        case when r < rounds then (case when (s % 2) = 1 then 1 else 2 end) else null end,
        case when r = rounds - 1 and t3_id is not null then t3_id else null end,
        case when r = rounds - 1 and t3_id is not null then s else null end
      ) returning id into mid;
      cur_ids := array_append(cur_ids, mid);
    end loop;
    prev_ids := cur_ids;
  end loop;

  -- Spread players across Round 1 matches (so BYEs go to top slots evenly)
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
    ends_at = greatest(ends_at, base_t + make_interval(mins => rounds * t.round_minutes))
  where id = t.id;
  return jsonb_build_object('ok', true, 'players', cnt, 'bracket_size', bs, 'rounds', rounds);
end $$;

-- ---------------------------------------------------------------- 7. Sync both leaderboard & knockout tournaments
create or replace function public.sync_tournaments() returns void
language plpgsql security definer set search_path = public as $$
declare t record; u record; m record;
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
end $$;

-- ---------------------------------------------------------------- 8. Player RPCs: Check-in & Server-Verified Complete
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
    return jsonb_build_object('ok', true, 'already', true, 'winner_uid', m.winner_uid, 'status', m.status);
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

-- ---------------------------------------------------------------- 9. Update tournaments_list & join_tournament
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
        'id', t.id, 'title', t.title, 'format', t.format, 'mode', t.mode,
        'entry_fee', t.entry_fee, 'prize_pool', t.prize_pool, 'prize_split', t.prize_split,
        'max_players', t.max_players, 'bracket_size', t.bracket_size, 'min_players', t.min_players,
        'round_minutes', t.round_minutes, 'checkin_minutes', t.checkin_minutes,
        'third_place', t.third_place, 'current_round', t.current_round,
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

create or replace function public.join_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; t public.tournaments; cnt int; bal bigint;
begin
  p := public.me_checked();
  perform public.sync_tournaments();
  if not public.cfgb('tournaments_enabled', true) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  select * into t from public.tournaments where id = p_id for update;
  if t.id is null or t.status not in ('open', 'live') or t.bracket_locked_at is not null then
    return jsonb_build_object('ok', false, 'reason', 'closed');
  end if;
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

-- ---------------------------------------------------------------- 10. Exclude knockout from report_game leaderboard scoring
-- (Knockout advances ONLY via server-verified knockout_complete_match()!)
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

  if online and public.cfgb('tournaments_enabled', true) then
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

  return jsonb_build_object('ok', true, 'reward', reward, 'xp', gain_xp, 'coins', bal, 'online', online, 'pays', pays, 'capped', capped, 'event', ev.title,
    'streak', streak, 'streak_bonus', s_bonus, 'challenge', jsonb_build_object('wins', cwins, 'target', public.cfgn('challenge_wins', 3), 'coins', c_bonus),
    'level', new_lv, 'level_bonus', l_bonus, 'tournaments', t_updates);
end $$;

-- ---------------------------------------------------------------- 11. Admin RPCs (Full Control including round_minutes & checkin_minutes!)
drop function if exists public.admin_save_tournament(uuid, text, text, int, int, jsonb, int, timestamptz, timestamptz, text);
create or replace function public.admin_save_tournament(
  p_id uuid, p_title text, p_mode text, p_entry_fee int, p_prize_pool int,
  p_prize_split jsonb, p_max_players int, p_starts_at timestamptz, p_ends_at timestamptz, p_status text,
  p_format text default 'leaderboard', p_bracket_size int default 8, p_min_players int default 4,
  p_round_minutes int default 30, p_checkin_minutes int default 5, p_third_place boolean default true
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
      format, bracket_size, min_players, round_minutes, checkin_minutes, third_place
    ) values (
      btrim(left(p_title, 100)), md, greatest(0, p_entry_fee), greatest(0, p_prize_pool),
      coalesce(p_prize_split, '[50,30,20]'::jsonb), mp, p_starts_at, p_ends_at, p_status,
      fmt, bs, least(greatest(2, p_min_players), bs), p_round_minutes, p_checkin_minutes, coalesce(p_third_place, true)
    ) returning id into tid;
  else
    update public.tournaments set
      title = btrim(left(p_title, 100)), mode = md, entry_fee = greatest(0, p_entry_fee),
      prize_pool = greatest(0, p_prize_pool), prize_split = coalesce(p_prize_split, prize_split),
      max_players = mp, starts_at = p_starts_at, ends_at = p_ends_at, status = p_status,
      format = fmt, bracket_size = bs, min_players = least(greatest(2, p_min_players), bs),
      round_minutes = p_round_minutes, checkin_minutes = p_checkin_minutes, third_place = coalesce(p_third_place, true)
    where id = p_id and status not in ('ended', 'cancelled') and bracket_locked_at is null
    returning id into tid;
  end if;
  if tid is null then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  perform public.admin_note('tournament', null, jsonb_build_object('id', tid, 'title', p_title, 'format', fmt, 'round_min', p_round_minutes));
  return jsonb_build_object('ok', true, 'id', tid);
end $$;

create or replace function public.admin_start_knockout(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_check();
  return public.generate_knockout_bracket(p_id);
end $$;

create or replace function public.admin_force_match_winner(p_match_id uuid, p_winner_uid uuid, p_note text default 'admin') returns jsonb
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; l_uid uuid;
begin
  perform public.admin_check();
  select * into m from public.tournament_matches where id = p_match_id;
  if m.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if p_winner_uid is null or (p_winner_uid is distinct from m.p1_uid and p_winner_uid is distinct from m.p2_uid) then
    return jsonb_build_object('ok', false, 'reason', 'bad_winner');
  end if;
  l_uid := case when p_winner_uid = m.p1_uid then m.p2_uid else m.p1_uid end;
  perform public.advance_knockout_winner(m.id, p_winner_uid, l_uid, 'walkover', left(coalesce(p_note, 'admin'), 80));
  perform public.admin_note('tm_force_win', p_winner_uid, jsonb_build_object('match', p_match_id, 'note', p_note));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_reschedule_match(p_match_id uuid, p_starts_at timestamptz) returns jsonb
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; t public.tournaments;
begin
  perform public.admin_check();
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null or m.status not in ('pending', 'checkin') then
    return jsonb_build_object('ok', false, 'reason', 'cannot_reschedule');
  end if;
  select * into t from public.tournaments where id = m.tournament_id;
  update public.tournament_matches set
    starts_at = p_starts_at,
    checkin_ends_at = p_starts_at + make_interval(mins => t.checkin_minutes),
    ends_at = p_starts_at + make_interval(mins => t.round_minutes)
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

create or replace function public.admin_list_tournaments() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  perform public.admin_check();
  perform public.sync_tournaments();
  return jsonb_build_object(
    'enabled', public.cfgb('tournaments_enabled', true),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id, 'title', t.title, 'format', t.format, 'mode', t.mode,
        'entry_fee', t.entry_fee, 'prize_pool', t.prize_pool, 'prize_split', t.prize_split,
        'max_players', t.max_players, 'bracket_size', t.bracket_size, 'min_players', t.min_players,
        'round_minutes', t.round_minutes, 'checkin_minutes', t.checkin_minutes, 'third_place', t.third_place,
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

-- Optional: keep brackets advancing on the exact minute even if nobody opens the app!
-- (Uncomment only if pg_cron extension is enabled in your Supabase project)
-- select cron.schedule('sync-ludo-tournaments', '* * * * *', $$select public.sync_tournaments();$$);
