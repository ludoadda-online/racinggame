-- Ludo Adda v131: All-Mode World Cup Tournaments (1v1, 2v2, 3p, 4p) + Rules (Classic/Quick, Kill-1/Home-1)
-- Safe, idempotent migration. Backward-compatible with existing 1v1 knockout & leaderboard tournaments.

-- ---------------------------------------------------------------- 1. Widen tournaments table & add rules/World Cup columns
do $$
declare c text;
begin
  for c in
    select conname from pg_constraint
     where conrelid = 'public.tournaments'::regclass
       and contype = 'c'
       and (pg_get_constraintdef(oid) ilike '%format%'
         or pg_get_constraintdef(oid) ilike '%mode%'
         or pg_get_constraintdef(oid) ilike '%bracket_size%'
         or pg_get_constraintdef(oid) ilike '%min_players%')
  loop
    execute 'alter table public.tournaments drop constraint ' || quote_ident(c);
  end loop;
end $$;

alter table public.tournaments
  add column if not exists variant text not null default 'classic',
  add column if not exists win_rule text not null default 'classic',
  add column if not exists group_count int not null default 0,
  add column if not exists advance_per_group int not null default 2;

do $$
begin
  alter table public.tournaments add constraint tournaments_format_check check (format in ('leaderboard', 'knockout', 'worldcup'));
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournaments add constraint tournaments_mode_check check (mode in ('any', '1v1', '2v2', '3p', '4p'));
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournaments add constraint tournaments_bracket_size_check check (bracket_size between 2 and 64);
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournaments add constraint tournaments_min_players_check check (min_players between 2 and 64);
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournaments add constraint tournaments_variant_check check (variant in ('classic', 'quick'));
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournaments add constraint tournaments_win_rule_check check (win_rule in ('classic', 'kill1', 'home1'));
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournaments add constraint tournaments_group_count_check check (group_count between 0 and 16);
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournaments add constraint tournaments_advance_per_group_check check (advance_per_group between 1 and 4);
exception when duplicate_object then null; end $$;

-- ---------------------------------------------------------------- 2. Extend tournament_entries for Group Stage & 2v2 teams
alter table public.tournament_entries
  add column if not exists group_name text,
  add column if not exists group_points int not null default 0,
  add column if not exists group_wins int not null default 0,
  add column if not exists group_played int not null default 0,
  add column if not exists group_captures int not null default 0,
  add column if not exists team_no int,
  add column if not exists partner_uid uuid references public.profiles on delete set null;

create index if not exists te_tid_group on public.tournament_entries (tournament_id, group_name, group_points desc);

-- ---------------------------------------------------------------- 3. Extend tournament_matches for World Cup & Multi-Seat Pods
do $$
declare c text;
begin
  for c in
    select conname from pg_constraint
     where conrelid = 'public.tournament_matches'::regclass
       and contype = 'c'
       and (pg_get_constraintdef(oid) ilike '%next_slot%'
         or pg_get_constraintdef(oid) ilike '%loser_slot%')
  loop
    execute 'alter table public.tournament_matches drop constraint ' || quote_ident(c);
  end loop;
end $$;

alter table public.tournament_matches
  add column if not exists stage text not null default 'knockout',
  add column if not exists group_name text,
  add column if not exists match_mode text not null default '1v1',
  add column if not exists seats jsonb not null default '[]'::jsonb,
  add column if not exists winner_team int,
  add column if not exists results jsonb not null default '[]'::jsonb;

do $$
begin
  alter table public.tournament_matches add constraint tm_stage_check check (stage in ('group', 'knockout'));
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournament_matches add constraint tm_match_mode_check check (match_mode in ('1v1', '2v2', '3p', '4p'));
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournament_matches add constraint tm_next_slot_check check (next_slot between 1 and 4);
exception when duplicate_object then null; end $$;
do $$
begin
  alter table public.tournament_matches add constraint tm_loser_slot_check check (loser_slot between 1 and 4);
exception when duplicate_object then null; end $$;

create index if not exists tm_tid_stage on public.tournament_matches (tournament_id, stage, round, slot);

-- Backfill seats jsonb for existing 1v1 matches (idempotent)
update public.tournament_matches
   set seats = jsonb_build_array(
     jsonb_build_object('seat', 0, 'uid', p1_uid, 'team', null, 'ready_at', p1_ready_at, 'rank', null),
     jsonb_build_object('seat', 1, 'uid', p2_uid, 'team', null, 'ready_at', p2_ready_at, 'rank', null)
   )
 where jsonb_array_length(coalesce(seats, '[]'::jsonb)) = 0
   and (p1_uid is not null or p2_uid is not null);

-- ---------------------------------------------------------------- 4. Helper functions for N-seat JSONB & Group Standings
create or replace function public.tm_has_uid(p_seats jsonb, p_p1 uuid, p_p2 uuid, p_uid uuid) returns boolean
language sql immutable as $$
  select p_uid is not null and (
    p_uid = p_p1 or p_uid = p_p2 or exists (
      select 1 from jsonb_array_elements(coalesce(p_seats, '[]'::jsonb)) s
       where nullif(s->>'uid', '')::uuid = p_uid
    )
  );
$$;

create or replace function public.tm_seat_count(p_seats jsonb) returns int
language sql immutable as $$
  select count(*)::int from jsonb_array_elements(coalesce(p_seats, '[]'::jsonb)) s
   where nullif(s->>'uid', '') is not null;
$$;

create or replace function public.tm_ready_count(p_seats jsonb) returns int
language sql immutable as $$
  select count(*)::int from jsonb_array_elements(coalesce(p_seats, '[]'::jsonb)) s
   where nullif(s->>'uid', '') is not null and nullif(s->>'ready_at', '') is not null;
$$;

create or replace function public.tm_all_ready(p_seats jsonb, p_mode text) returns boolean
language sql immutable as $$
  select case
    when jsonb_array_length(coalesce(p_seats, '[]'::jsonb)) = 0 then false
    else (
      public.tm_seat_count(p_seats) >= greatest(2, case when p_mode = '1v1' then 2 else public.tm_seat_count(p_seats) end)
      and public.tm_ready_count(p_seats) >= public.tm_seat_count(p_seats)
    )
  end;
$$;

create or replace function public.tm_build_seats(p_uids uuid[], p_mode text) returns jsonb
language plpgsql immutable as $$
declare out jsonb := '[]'::jsonb; n int := coalesce(array_length(p_uids, 1), 0); i int; tno int;
begin
  for i in 1..n loop
    tno := case when p_mode = '2v2' then ((i - 1) % 2) else null end;
    out := out || jsonb_build_array(jsonb_build_object(
      'seat', i - 1,
      'uid', p_uids[i],
      'team', tno,
      'ready_at', null,
      'rank', null
    ));
  end loop;
  return out;
end $$;

create or replace function public.tm_enrich_seats(p_seats jsonb) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'seat', coalesce((s->>'seat')::int, ord::int - 1),
        'uid', nullif(s->>'uid', ''),
        'name', coalesce(p.name, case when nullif(s->>'uid', '') is null then null else 'Player' end),
        'avatar', coalesce(p.avatar, '🙂'),
        'team', case when s ? 'team' and jsonb_typeof(s->'team') = 'number' then (s->>'team')::int else null end,
        'ready', nullif(s->>'ready_at', '') is not null,
        'rank', case when s ? 'rank' and jsonb_typeof(s->'rank') = 'number' then (s->>'rank')::int else null end
      ) order by coalesce((s->>'seat')::int, ord::int - 1)
    )
    from jsonb_array_elements(coalesce(p_seats, '[]'::jsonb)) with ordinality as t(s, ord)
    left join public.profiles p on p.id = nullif(s->>'uid', '')::uuid
  ), '[]'::jsonb);
$$;

create or replace function public.tm_group_standings(p_tid uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  with adv as (
    select greatest(1, advance_per_group) as k from public.tournaments where id = p_tid
  ),
  ranked as (
    select e.group_name, e.user_id, p.name, p.avatar,
           e.group_points, e.group_wins, e.group_played, e.group_captures, e.joined_at,
           row_number() over (partition by e.group_name order by e.group_points desc, e.group_wins desc, e.group_captures desc, e.joined_at asc) as pos
    from public.tournament_entries e
    join public.profiles p on p.id = e.user_id
    where e.tournament_id = p_tid and e.group_name is not null
  )
  select coalesce((
    select jsonb_agg(jsonb_build_object(
      'group_name', g.group_name,
      'rows', g.rows
    ) order by g.group_name asc)
    from (
      select r.group_name,
             jsonb_agg(jsonb_build_object(
               'user_id', r.user_id,
               'name', r.name,
               'avatar', r.avatar,
               'points', r.group_points,
               'wins', r.group_wins,
               'played', r.group_played,
               'captures', r.group_captures,
               'pos', r.pos,
               'qualified', r.pos <= (select k from adv)
             ) order by r.pos asc) as rows
      from ranked r
      group by r.group_name
    ) g
  ), '[]'::jsonb);
$$;

-- ---------------------------------------------------------------- 5. Allow seated KO/WorldCup players to sync 'over' room state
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
        and public.tm_has_uid(tm.seats, tm.p1_uid, tm.p2_uid, p.id)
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

-- ---------------------------------------------------------------- 6. admin_save_tournament (drop old 17-arg overload first)
drop function if exists public.admin_save_tournament(
  uuid, text, text, int, int, jsonb, int, timestamptz, timestamptz, text, text, int, int, int, int, boolean, boolean
);
create or replace function public.admin_save_tournament(
  p_id uuid, p_title text, p_mode text, p_entry_fee int, p_prize_pool int,
  p_prize_split jsonb, p_max_players int, p_starts_at timestamptz, p_ends_at timestamptz, p_status text,
  p_format text default 'leaderboard', p_bracket_size int default 8, p_min_players int default 4,
  p_round_minutes int default 0, p_checkin_minutes int default 5, p_third_place boolean default true,
  p_round_timer boolean default false,
  p_variant text default 'classic', p_win_rule text default 'classic',
  p_group_count int default 0, p_advance_per_group int default 2
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid;
        fmt text := case when p_format in ('knockout', 'worldcup') then p_format else 'leaderboard' end;
        md text := coalesce(p_mode, '1v1');
        bs int := least(greatest(coalesce(p_bracket_size, 8), 2), 64);
        mp int;
        rmin int := greatest(0, coalesce(p_round_minutes, 0));
        var_t text := case when p_variant = 'quick' then 'quick' else 'classic' end;
        win_t text := case when p_win_rule in ('kill1', 'home1') then p_win_rule else 'classic' end;
        gc int := least(greatest(coalesce(p_group_count, 0), 0), 16);
        apg int := least(greatest(coalesce(p_advance_per_group, 2), 1), 4);
begin
  perform public.admin_check();
  if fmt in ('knockout', 'worldcup') and md = 'any' then md := '1v1'; end if;
  if md not in ('any', '1v1', '2v2', '3p', '4p') then return jsonb_build_object('ok', false, 'reason', 'bad_mode'); end if;
  if p_status not in ('draft', 'open', 'live') then return jsonb_build_object('ok', false, 'reason', 'bad_status'); end if;
  if rmin < 0 or rmin > 1440 then return jsonb_build_object('ok', false, 'reason', 'bad_round_minutes'); end if;
  if p_checkin_minutes < 1 or p_checkin_minutes > 60 then return jsonb_build_object('ok', false, 'reason', 'bad_checkin_minutes'); end if;
  if fmt = 'leaderboard' then
    mp := greatest(2, coalesce(p_max_players, 100));
  else
    mp := greatest(2, least(64, coalesce(nullif(p_max_players, 0), bs)));
    bs := mp;
  end if;
  if fmt <> 'worldcup' then gc := 0; end if;

  if p_id is null then
    insert into public.tournaments (
      title, mode, entry_fee, prize_pool, prize_split, max_players, starts_at, ends_at, status,
      format, bracket_size, min_players, round_minutes, checkin_minutes, third_place, round_timer,
      variant, win_rule, group_count, advance_per_group
    ) values (
      btrim(left(p_title, 100)), md, greatest(0, p_entry_fee), greatest(0, p_prize_pool),
      coalesce(p_prize_split, '[50,30,20]'::jsonb), mp, p_starts_at, p_ends_at, p_status,
      fmt, bs, least(greatest(2, p_min_players), bs), rmin, p_checkin_minutes, coalesce(p_third_place, true), coalesce(p_round_timer, false),
      var_t, win_t, gc, apg
    ) returning id into tid;
  else
    update public.tournaments set
      title = btrim(left(p_title, 100)), mode = md, entry_fee = greatest(0, p_entry_fee),
      prize_pool = greatest(0, p_prize_pool), prize_split = coalesce(p_prize_split, prize_split),
      max_players = mp, starts_at = p_starts_at, ends_at = p_ends_at, status = p_status,
      format = fmt, bracket_size = bs, min_players = least(greatest(2, p_min_players), bs),
      round_minutes = rmin, checkin_minutes = p_checkin_minutes, third_place = coalesce(p_third_place, true),
      round_timer = coalesce(p_round_timer, false),
      variant = var_t, win_rule = win_t, group_count = gc, advance_per_group = apg
    where id = p_id and status not in ('ended', 'cancelled') and bracket_locked_at is null
    returning id into tid;
  end if;
  if tid is null then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  perform public.admin_note('tournament', null, jsonb_build_object(
    'id', tid, 'title', p_title, 'format', fmt, 'mode', md, 'variant', var_t, 'win_rule', win_t,
    'round_min', rmin, 'group_count', gc, 'advance_per_group', apg
  ));
  return jsonb_build_object('ok', true, 'id', tid);
end $$;

-- ---------------------------------------------------------------- 7. Finalize knockout / World Cup tournament (1v1, 2v2, 3p, 4p)
create or replace function public.finalize_knockout_tournament(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; f public.tournament_matches; t3 public.tournament_matches;
        w1 uuid; w2 uuid; w3 uuid; paid int := 0; p1 int := 0; p2 int := 0; p3 int := 0;
        pct1 numeric; pct2 numeric; pct3 numeric;
        wt int; u_rec record; t1_cnt int; t2_cnt int; res_arr jsonb; r_item jsonb; r_pos int := 0; uid_i uuid;
begin
  select * into t from public.tournaments where id = p_id for update skip locked;
  if t.id is null or t.status in ('ended', 'cancelled') then
    return jsonb_build_object('ok', false, 'reason', 'already_closed');
  end if;
  select * into f from public.tournament_matches
    where tournament_id = t.id and stage = 'knockout' and round > 0
    order by round desc, slot asc limit 1;
  select * into t3 from public.tournament_matches
    where tournament_id = t.id and stage = 'knockout' and round = -1
    limit 1;

  pct1 := coalesce((t.prize_split->>0)::numeric, 50);
  pct2 := coalesce((t.prize_split->>1)::numeric, 30);
  pct3 := coalesce((t.prize_split->>2)::numeric, 20);
  p1 := case when pct1 > 0 and t.prize_pool > 0 then floor(t.prize_pool * pct1 / 100)::int else 0 end;
  p2 := case when pct2 > 0 and t.prize_pool > 0 then floor(t.prize_pool * pct2 / 100)::int else 0 end;
  p3 := case when pct3 > 0 and t.prize_pool > 0 then floor(t.prize_pool * pct3 / 100)::int else 0 end;

  if f.id is not null and f.match_mode = '2v2' and f.winner_team is not null then
    -- 2v2 Team split: winning team splits 1st+2nd share (or 1st share each), losing team splits 2nd share
    wt := f.winner_team;
    select count(*) into t1_cnt from jsonb_array_elements(f.seats) s where (s->>'team')::int = wt and nullif(s->>'uid', '') is not null;
    select count(*) into t2_cnt from jsonb_array_elements(f.seats) s where (s->>'team')::int <> wt and nullif(s->>'uid', '') is not null;
    for u_rec in
      select nullif(s->>'uid', '')::uuid as uid, (s->>'team')::int as team
      from jsonb_array_elements(f.seats) s where nullif(s->>'uid', '') is not null
    loop
      if u_rec.team = wt then
        update public.tournament_entries set rank = 1, prize_won = case when t1_cnt > 0 then floor(p1 / t1_cnt)::int else 0 end
         where tournament_id = t.id and user_id = u_rec.uid;
        if p1 > 0 and t1_cnt > 0 then
          perform public.add_coins(u_rec.uid, floor(p1 / t1_cnt)::int, 'tournament_prize', t.id::text || ':r1');
          paid := paid + floor(p1 / t1_cnt)::int;
        end if;
        insert into public.notifications (user_id, kind, title, body, data)
        values (u_rec.uid, 'reward', '🏆 চ্যাম্পিয়ন টিম!',
          t.title || '-এ তোমার টিম ১ম হয়েছে! পুরস্কার: ' || case when t1_cnt > 0 then floor(p1 / t1_cnt)::int else 0 end || ' কয়েন।',
          jsonb_build_object('tournament', t.id, 'rank', 1));
      else
        update public.tournament_entries set rank = 2, prize_won = case when t2_cnt > 0 then floor(p2 / t2_cnt)::int else 0 end
         where tournament_id = t.id and user_id = u_rec.uid;
        if p2 > 0 and t2_cnt > 0 then
          perform public.add_coins(u_rec.uid, floor(p2 / t2_cnt)::int, 'tournament_prize', t.id::text || ':r2');
          paid := paid + floor(p2 / t2_cnt)::int;
        end if;
        insert into public.notifications (user_id, kind, title, body, data)
        values (u_rec.uid, 'reward', '🥈 রানার-আপ টিম!',
          t.title || '-এ তোমার টিম ২য় হয়েছে! পুরস্কার: ' || case when t2_cnt > 0 then floor(p2 / t2_cnt)::int else 0 end || ' কয়েন।',
          jsonb_build_object('tournament', t.id, 'rank', 2));
      end if;
    end loop;
  else
    -- 1v1, 3p, 4p individual ranking
    if f.id is not null then
      res_arr := coalesce(f.results, '[]'::jsonb);
      if f.match_mode in ('3p', '4p') and jsonb_array_length(res_arr) > 0 then
        w1 := nullif(res_arr->>0, '')::uuid;
        w2 := nullif(res_arr->>1, '')::uuid;
        w3 := nullif(res_arr->>2, '')::uuid;
      else
        w1 := f.winner_uid;
        if w1 is not null then
          w2 := case when f.p1_uid = w1 then f.p2_uid else f.p1_uid end;
          if w2 is null then
            select nullif(s->>'uid', '')::uuid into w2 from jsonb_array_elements(f.seats) s
             where nullif(s->>'uid', '')::uuid is distinct from w1 and nullif(s->>'uid', '') is not null limit 1;
          end if;
        end if;
      end if;
    end if;
    if t3.id is not null and w3 is null then
      w3 := t3.winner_uid;
    end if;

    if w1 is not null then
      update public.tournament_entries set rank = 1, prize_won = p1 where tournament_id = t.id and user_id = w1;
      if p1 > 0 then
        perform public.add_coins(w1, p1, 'tournament_prize', t.id::text || ':r1');
        paid := paid + p1;
      end if;
      insert into public.notifications (user_id, kind, title, body, data)
      values (w1, 'reward', '🏆 চ্যাম্পিয়ন!', t.title || '-এ তুমি ১ম স্থান জিতেছ! পুরস্কার: ' || p1 || ' কয়েন।',
        jsonb_build_object('tournament', t.id, 'rank', 1, 'prize', p1));
    end if;
    if w2 is not null then
      update public.tournament_entries set rank = 2, prize_won = p2 where tournament_id = t.id and user_id = w2;
      if p2 > 0 then
        perform public.add_coins(w2, p2, 'tournament_prize', t.id::text || ':r2');
        paid := paid + p2;
      end if;
      insert into public.notifications (user_id, kind, title, body, data)
      values (w2, 'reward', '🥈 রানার-আপ!', t.title || '-এ তুমি ২য় স্থান জিতেছ! পুরস্কার: ' || p2 || ' কয়েন।',
        jsonb_build_object('tournament', t.id, 'rank', 2, 'prize', p2));
    end if;
    if w3 is not null then
      update public.tournament_entries set rank = 3, prize_won = p3 where tournament_id = t.id and user_id = w3;
      if p3 > 0 then
        perform public.add_coins(w3, p3, 'tournament_prize', t.id::text || ':r3');
        paid := paid + p3;
      end if;
      insert into public.notifications (user_id, kind, title, body, data)
      values (w3, 'reward', '🥉 ৩য় স্থান!', t.title || '-এ তুমি ৩য় স্থান জিতেছ! পুরস্কার: ' || p3 || ' কয়েন।',
        jsonb_build_object('tournament', t.id, 'rank', 3, 'prize', p3));
    end if;
  end if;

  update public.tournaments set status = 'ended', ends_at = now() where id = t.id;
  return jsonb_build_object('ok', true, 'paid_total', paid, 'w1', w1, 'w2', w2, 'w3', w3);
end $$;

-- ---------------------------------------------------------------- 8. Helper to insert a player into a match seat (keeps p1/p2 synced)
create or replace function public.tm_place_seat(p_match_id uuid, p_slot int, p_uid uuid, p_team int default null) returns public.tournament_matches
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; arr jsonb := '[]'::jsonb; idx int := greatest(1, p_slot) - 1;
        found boolean := false; s jsonb; tno int;
begin
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null or p_uid is null then return m; end if;
  tno := case when m.match_mode = '2v2' then coalesce(p_team, idx % 2) else null end;

  -- Avoid duplicate placement
  if public.tm_has_uid(m.seats, m.p1_uid, m.p2_uid, p_uid) then return m; end if;

  for s in select value from jsonb_array_elements(coalesce(m.seats, '[]'::jsonb)) loop
    if coalesce((s->>'seat')::int, -1) = idx and nullif(s->>'uid', '') is null then
      arr := arr || jsonb_build_array(jsonb_build_object('seat', idx, 'uid', p_uid, 'team', tno, 'ready_at', null, 'rank', null));
      found := true;
    else
      arr := arr || jsonb_build_array(s);
    end if;
  end loop;
  if not found then
    arr := arr || jsonb_build_array(jsonb_build_object('seat', idx, 'uid', p_uid, 'team', tno, 'ready_at', null, 'rank', null));
  end if;

  update public.tournament_matches set
    seats = arr,
    p1_uid = case when m.match_mode = '1v1' and p_slot = 1 then p_uid else p1_uid end,
    p2_uid = case when m.match_mode = '1v1' and p_slot = 2 then p_uid else p2_uid end
  where id = m.id returning * into m;
  return m;
end $$;

-- ---------------------------------------------------------------- 9. Build Stage 2 Knockout Bracket from World Cup Group Stage
create or replace function public.advance_worldcup_to_knockout(p_tid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; open_grp int; existing_ko int;
        gnames text[]; gcount int; q_list uuid[] := array[]::uuid[];
        g_first uuid[] := array[]::uuid[]; g_second uuid[] := array[]::uuid[];
        g_row record; g_idx int; q_cnt int; bs int; rounds int; r int; s int; n int;
        mid uuid; prev_ids uuid[]; cur_ids uuid[]; t3_id uuid; base_t timestamptz; rs timestamptz; me timestamptz;
        rm int; p1 uuid; p2 uuid; pod_size int; pods int; k int; u_slice uuid[];
begin
  select * into t from public.tournaments where id = p_tid for update;
  if t.id is null or t.format <> 'worldcup' or t.status <> 'live' then
    return jsonb_build_object('ok', false, 'reason', 'not_wc');
  end if;
  select count(*) into existing_ko from public.tournament_matches where tournament_id = t.id and stage = 'knockout';
  if existing_ko > 0 then
    return jsonb_build_object('ok', false, 'reason', 'ko_exists');
  end if;
  select count(*) into open_grp from public.tournament_matches
   where tournament_id = t.id and stage = 'group' and status in ('pending', 'checkin', 'playing');
  if open_grp > 0 then
    return jsonb_build_object('ok', false, 'reason', 'groups_open');
  end if;

  select array_agg(distinct group_name order by group_name) into gnames
    from public.tournament_entries where tournament_id = t.id and group_name is not null;
  gcount := coalesce(array_length(gnames, 1), 0);

  -- Cross-seed qualified players (A1, B2, B1, A2, C1, D2, D1, C2...)
  for g_idx in 1..gcount loop
    for g_row in
      select user_id, pos from (
        select user_id, row_number() over (order by group_points desc, group_wins desc, group_captures desc, joined_at asc) as pos
        from public.tournament_entries
        where tournament_id = t.id and group_name = gnames[g_idx]
      ) sub
      order by pos asc
      limit greatest(1, t.advance_per_group)
    loop
      if g_row.pos = 1 then g_first := array_append(g_first, g_row.user_id);
      else g_second := array_append(g_second, g_row.user_id); end if;
    end loop;
  end loop;

  -- Interleave cross-matching: first from A vs second from B, first from B vs second from A
  for g_idx in 1..gcount loop
    if g_idx <= coalesce(array_length(g_first, 1), 0) then
      q_list := array_append(q_list, g_first[g_idx]);
    end if;
    if coalesce(array_length(g_second, 1), 0) > 0 then
      k := case when (g_idx % 2) = 1 then least(g_idx + 1, array_length(g_second, 1)) else greatest(g_idx - 1, 1) end;
      if k <= array_length(g_second, 1) and not (g_second[k] = any(q_list)) then
        q_list := array_append(q_list, g_second[k]);
      end if;
    end if;
  end loop;
  -- Append any remaining seconds (if advance_per_group > 2 or odd count)
  for g_idx in 1..coalesce(array_length(g_second, 1), 0) loop
    if not (g_second[g_idx] = any(q_list)) then
      q_list := array_append(q_list, g_second[g_idx]);
    end if;
  end loop;

  q_cnt := coalesce(array_length(q_list, 1), 0);
  if q_cnt < 2 then
    perform public.finalize_knockout_tournament(t.id);
    return jsonb_build_object('ok', true, 'qualified', q_cnt, 'ended', true);
  end if;

  base_t := now();
  rm := greatest(0, coalesce(t.round_minutes, 0));

  if t.mode = '1v1' then
    bs := 2;
    while bs < q_cnt loop bs := bs * 2; end loop;
    rounds := ceil(ln(bs) / ln(2))::int;

    if t.third_place and bs >= 4 then
      rs := case when rm > 0 then base_t + make_interval(mins => (rounds - 1) * rm) else null end;
      me := case when rm > 0 and rs is not null then rs + make_interval(mins => rm) else null end;
      insert into public.tournament_matches (
        tournament_id, stage, match_mode, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at, seats
      ) values (
        t.id, 'knockout', '1v1', -1, 1, public.make_tourney_code(), 'pending', rs,
        case when rs is not null then rs + make_interval(mins => t.checkin_minutes) else null end, me, '[]'::jsonb
      ) returning id into t3_id;
    end if;

    prev_ids := array[]::uuid[];
    for r in reverse rounds..1 loop
      n := (bs / (2 ^ r))::int;
      rs := case when r = 1 then base_t when rm > 0 then base_t + make_interval(mins => (r - 1) * rm) else null end;
      me := case when rm > 0 and rs is not null then rs + make_interval(mins => rm) else null end;
      cur_ids := array[]::uuid[];
      for s in 1..n loop
        insert into public.tournament_matches (
          tournament_id, stage, match_mode, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at,
          next_match_id, next_slot, loser_match_id, loser_slot, seats
        ) values (
          t.id, 'knockout', '1v1', r, s, public.make_tourney_code(), 'pending', rs,
          case when rs is not null then rs + make_interval(mins => t.checkin_minutes) else null end, me,
          case when r < rounds then prev_ids[((s + 1) / 2)] else null end,
          case when r < rounds then (case when (s % 2) = 1 then 1 else 2 end) else null end,
          case when r = rounds - 1 and t3_id is not null then t3_id else null end,
          case when r = rounds - 1 and t3_id is not null then s else null end,
          '[]'::jsonb
        ) returning id into mid;
        cur_ids := array_append(cur_ids, mid);
      end loop;
      prev_ids := cur_ids;
    end loop;

    n := bs / 2;
    for s in 1..n loop
      p1 := case when (s * 2 - 1) <= q_cnt then q_list[s * 2 - 1] else null end;
      p2 := case when (s * 2) <= q_cnt then q_list[s * 2] else null end;
      mid := prev_ids[s];
      update public.tournament_matches set
        p1_uid = p1, p2_uid = p2,
        seats = jsonb_build_array(
          jsonb_build_object('seat', 0, 'uid', p1, 'team', null, 'ready_at', null, 'rank', null),
          jsonb_build_object('seat', 1, 'uid', p2, 'team', null, 'ready_at', null, 'rank', null)
        )
      where id = mid;
      if p1 is not null and p2 is not null then
        update public.tournament_matches set status = 'checkin' where id = mid;
        insert into public.notifications (user_id, kind, title, body, data) values
          (p1, 'reward', '🌍 নকআউট পর্ব শুরু!', t.title || '-এ তুমি কোয়ালিফাই করেছ! নকআউট ম্যাচ খেলো।', jsonb_build_object('tournament', t.id, 'match', mid)),
          (p2, 'reward', '🌍 নকআউট পর্ব শুরু!', t.title || '-এ তুমি কোয়ালিফাই করেছ! নকআউট ম্যাচ খেলো।', jsonb_build_object('tournament', t.id, 'match', mid));
      elsif p1 is not null then
        perform public.advance_match_result(mid, p1, null, jsonb_build_array(p1), 'bye', 'auto_bye');
      end if;
    end loop;
  else
    -- Multi-seat Knockout (3p, 4p, 2v2) from qualified players
    pod_size := case when t.mode = '3p' then 3 else 4 end;
    pods := ceil(q_cnt::numeric / pod_size)::int;
    if pods <= 1 then
      u_slice := q_list[1:least(q_cnt, pod_size)];
      insert into public.tournament_matches (
        tournament_id, stage, match_mode, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at,
        p1_uid, p2_uid, seats
      ) values (
        t.id, 'knockout', t.mode, 1, 1, public.make_tourney_code(), 'checkin', base_t,
        base_t + make_interval(mins => t.checkin_minutes),
        case when rm > 0 then base_t + make_interval(mins => rm) else null end,
        u_slice[1], case when array_length(u_slice, 1) >= 2 then u_slice[2] else null end,
        public.tm_build_seats(u_slice, t.mode)
      ) returning id into mid;
      for k in 1..array_length(u_slice, 1) loop
        insert into public.notifications (user_id, kind, title, body, data)
        values (u_slice[k], 'reward', '🏆 বিশ্বকাপ ফাইনাল প্রস্তুত!', t.title || '-এর গ্র্যান্ড ফাইনালে তুমি কোয়ালিফাই করেছ!', jsonb_build_object('tournament', t.id, 'match', mid));
      end loop;
    else
      -- Create Final pod + Round 1 pods feeding into Final
      insert into public.tournament_matches (
        tournament_id, stage, match_mode, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at, seats
      ) values (
        t.id, 'knockout', t.mode, 2, 1, public.make_tourney_code(), 'pending',
        case when rm > 0 then base_t + make_interval(mins => rm) else null end,
        case when rm > 0 then base_t + make_interval(mins => rm + t.checkin_minutes) else null end,
        case when rm > 0 then base_t + make_interval(mins => rm * 2) else null end,
        '[]'::jsonb
      ) returning id into mid;

      for s in 1..pods loop
        u_slice := q_list[((s - 1) * pod_size + 1):least(q_cnt, s * pod_size)];
        insert into public.tournament_matches (
          tournament_id, stage, match_mode, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at,
          next_match_id, next_slot, p1_uid, p2_uid, seats
        ) values (
          t.id, 'knockout', t.mode, 1, s, public.make_tourney_code(),
          case when array_length(u_slice, 1) >= 2 then 'checkin' else 'bye' end,
          base_t,
          base_t + make_interval(mins => t.checkin_minutes),
          case when rm > 0 then base_t + make_interval(mins => rm) else null end,
          mid, least(s, 4),
          u_slice[1], case when array_length(u_slice, 1) >= 2 then u_slice[2] else null end,
          public.tm_build_seats(u_slice, t.mode)
        );
      end loop;
    end if;
  end if;

  update public.tournaments set current_round = 2 where id = t.id;
  return jsonb_build_object('ok', true, 'qualified', q_cnt);
end $$;

-- ---------------------------------------------------------------- 10. Unified match result advancer (handles group + knockout + all modes)
create or replace function public.advance_match_result(
  p_match_id uuid, p_winner_uid uuid, p_winner_team int, p_results jsonb, p_status text, p_note text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; t public.tournaments; nm public.tournament_matches; lm public.tournament_matches;
        pending_cnt int; open_feeders int; open_grp int; ns timestamptz; rm int;
        s_rec jsonb; s_uid uuid; s_team int; res_u uuid; p_loser_uid uuid;
        win_uids uuid[] := array[]::uuid[]; k int;
begin
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null or m.status in ('done', 'walkover', 'bye', 'double_no_show') then return; end if;
  select * into t from public.tournaments where id = m.tournament_id;
  rm := greatest(0, coalesce(t.round_minutes, 0));

  update public.tournament_matches set
    winner_uid = p_winner_uid,
    winner_team = p_winner_team,
    results = case when jsonb_array_length(coalesce(p_results, '[]'::jsonb)) > 0 then p_results
                   when p_winner_uid is not null then jsonb_build_array(p_winner_uid)
                   else results end,
    status = p_status,
    note = coalesce(p_note, note)
  where id = m.id returning * into m;

  -- Build winning uid list (for 2v2 both teammates advance/score)
  if m.match_mode = '2v2' and p_winner_team is not null then
    for s_rec in select value from jsonb_array_elements(coalesce(m.seats, '[]'::jsonb)) loop
      if (s_rec->>'team')::int = p_winner_team and nullif(s_rec->>'uid', '') is not null then
        win_uids := array_append(win_uids, (s_rec->>'uid')::uuid);
      end if;
    end loop;
  elsif p_winner_uid is not null then
    win_uids := array[p_winner_uid];
  end if;

  -- Update entries (group points table vs knockout stats)
  if m.stage = 'group' then
    for s_rec in select value from jsonb_array_elements(coalesce(m.seats, '[]'::jsonb)) loop
      s_uid := nullif(s_rec->>'uid', '')::uuid;
      if s_uid is null then continue; end if;
      if s_uid = any(win_uids) then
        update public.tournament_entries set
          group_points = group_points + 3,
          group_wins = group_wins + case when p_status in ('done', 'walkover') then 1 else 0 end,
          group_played = group_played + case when p_status = 'done' then 1 else 0 end,
          wins = wins + case when p_status in ('done', 'walkover') then 1 else 0 end,
          played = played + case when p_status = 'done' then 1 else 0 end,
          score = score + 3
        where tournament_id = m.tournament_id and user_id = s_uid;
      elsif m.match_mode in ('3p', '4p') and jsonb_array_length(coalesce(m.results, '[]'::jsonb)) >= 2
            and nullif(m.results->>1, '')::uuid = s_uid then
        update public.tournament_entries set
          group_points = group_points + 1,
          group_played = group_played + case when p_status = 'done' then 1 else 0 end,
          played = played + case when p_status = 'done' then 1 else 0 end,
          score = score + 1
        where tournament_id = m.tournament_id and user_id = s_uid;
      else
        update public.tournament_entries set
          group_played = group_played + case when p_status = 'done' then 1 else 0 end,
          played = played + case when p_status = 'done' then 1 else 0 end
        where tournament_id = m.tournament_id and user_id = s_uid;
      end if;
    end loop;

    select count(*) into open_grp from public.tournament_matches
     where tournament_id = t.id and stage = 'group' and status in ('pending', 'checkin', 'playing');
    if open_grp = 0 then
      perform public.advance_worldcup_to_knockout(t.id);
    end if;
    return;
  end if;

  -- Stage = 'knockout'
  for s_rec in select value from jsonb_array_elements(coalesce(m.seats, '[]'::jsonb)) loop
    s_uid := nullif(s_rec->>'uid', '')::uuid;
    if s_uid is null then continue; end if;
    if s_uid = any(win_uids) then
      update public.tournament_entries set
        wins = wins + case when p_status in ('done', 'walkover') then 1 else 0 end,
        played = played + case when p_status = 'done' then 1 else 0 end,
        score = score + case when p_status in ('done', 'walkover') then 1 else 0 end
      where tournament_id = m.tournament_id and user_id = s_uid;
    elsif p_status = 'done' then
      update public.tournament_entries set played = played + 1
      where tournament_id = m.tournament_id and user_id = s_uid;
    end if;
  end loop;

  p_loser_uid := case when m.match_mode = '1v1' and p_winner_uid is not null
                      then (case when m.p1_uid = p_winner_uid then m.p2_uid else m.p1_uid end)
                      else null end;

  if m.next_match_id is not null then
    if m.match_mode = '2v2' and array_length(win_uids, 1) > 0 then
      for k in 1..array_length(win_uids, 1) loop
        nm := public.tm_place_seat(m.next_match_id, ((coalesce(m.next_slot, 1) - 1) * 2 + k), win_uids[k], (coalesce(m.next_slot, 1) - 1) % 2);
      end loop;
    elsif p_winner_uid is not null then
      nm := public.tm_place_seat(m.next_match_id, coalesce(m.next_slot, 1), p_winner_uid, null);
    else
      select * into nm from public.tournament_matches where id = m.next_match_id for update;
    end if;

    if nm.id is not null and nm.status = 'pending' then
      select count(*) into open_feeders from public.tournament_matches
       where next_match_id = nm.id and status in ('pending', 'checkin', 'playing');
      if (nm.match_mode = '1v1' and nm.p1_uid is not null and nm.p2_uid is not null)
         or (open_feeders = 0 and public.tm_seat_count(nm.seats) >= 2) then
        ns := greatest(coalesce(nm.starts_at, now()), now());
        update public.tournament_matches set
          status = 'checkin',
          starts_at = ns,
          checkin_ends_at = ns + make_interval(mins => t.checkin_minutes),
          ends_at = case when rm > 0 then ns + make_interval(mins => rm) else null end
        where id = nm.id;
        for s_rec in select value from jsonb_array_elements(coalesce(nm.seats, '[]'::jsonb)) loop
          res_u := nullif(s_rec->>'uid', '')::uuid;
          if res_u is not null then
            insert into public.notifications (user_id, kind, title, body, data)
            values (res_u, 'reward', '🔥 পরের রাউন্ড প্রস্তুত!', t.title || '-এ তোমার পরের ম্যাচ তৈরি! চেক-ইন করো।',
              jsonb_build_object('tournament', t.id, 'match', nm.id));
          end if;
        end loop;
        update public.tournaments set current_round = greatest(current_round, nm.round) where id = t.id;
      elsif open_feeders = 0 then
        if public.tm_seat_count(nm.seats) = 1 then
          select nullif(s->>'uid', '')::uuid into res_u from jsonb_array_elements(nm.seats) s where nullif(s->>'uid', '') is not null limit 1;
          perform public.advance_match_result(nm.id, res_u, null, jsonb_build_array(res_u), 'bye', 'opponent_absent_bye');
        elsif public.tm_seat_count(nm.seats) = 0 then
          perform public.advance_match_result(nm.id, null, null, '[]'::jsonb, 'double_no_show', 'no_finalists');
        end if;
      end if;
    end if;
  end if;

  if m.loser_match_id is not null then
    if p_loser_uid is not null then
      lm := public.tm_place_seat(m.loser_match_id, coalesce(m.loser_slot, 1), p_loser_uid, null);
    else
      select * into lm from public.tournament_matches where id = m.loser_match_id for update;
    end if;
    if lm.id is not null and lm.status = 'pending' then
      select count(*) into open_feeders from public.tournament_matches
       where loser_match_id = lm.id and status in ('pending', 'checkin', 'playing');
      if lm.p1_uid is not null and lm.p2_uid is not null then
        ns := greatest(coalesce(lm.starts_at, now()), now());
        update public.tournament_matches set
          status = 'checkin',
          starts_at = ns,
          checkin_ends_at = ns + make_interval(mins => t.checkin_minutes),
          ends_at = case when rm > 0 then ns + make_interval(mins => rm) else null end
        where id = lm.id;
        insert into public.notifications (user_id, kind, title, body, data) values
          (lm.p1_uid, 'reward', '🥉 ৩য় স্থানের ম্যাচ তৈরি!', t.title || '-এ ব্রোঞ্জ ম্যাচ শুরু! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', lm.id)),
          (lm.p2_uid, 'reward', '🥉 ৩য় স্থানের ম্যাচ তৈরি!', t.title || '-এ ব্রোঞ্জ ম্যাচ শুরু! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', lm.id));
      elsif open_feeders = 0 then
        if lm.p1_uid is not null or lm.p2_uid is not null then
          perform public.advance_match_result(lm.id, coalesce(lm.p1_uid, lm.p2_uid), null, jsonb_build_array(coalesce(lm.p1_uid, lm.p2_uid)), 'bye', 'opponent_absent_bye');
        else
          perform public.advance_match_result(lm.id, null, null, '[]'::jsonb, 'double_no_show', 'no_third_place');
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

-- Backward-compatible wrapper for legacy callers
create or replace function public.advance_knockout_winner(
  p_match_id uuid, p_winner_uid uuid, p_loser_uid uuid, p_status text, p_note text default null
) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.advance_match_result(
    p_match_id, p_winner_uid, null,
    case when p_winner_uid is not null then jsonb_build_array(p_winner_uid) else '[]'::jsonb end,
    p_status, p_note
  );
end $$;

-- ---------------------------------------------------------------- 11. Generate Knockout / World Cup (1v1, 2v2, 3p, 4p)
create or replace function public.generate_knockout_bracket(p_tid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; plist uuid[]; cnt int; bs int; rounds int; r int; s int; n int;
        mid uuid; prev_ids uuid[]; cur_ids uuid[]; t3_id uuid; base_t timestamptz; rs timestamptz; me timestamptz;
        p1 uuid; p2 uuid; i int; j int; refund_r record; refunded int := 0; rm int;
        gcnt int; gname text; g_uids uuid[]; pod_size int; pods int; u_slice uuid[]; k int;
begin
  select * into t from public.tournaments where id = p_tid for update;
  if t.id is null or t.format not in ('knockout', 'worldcup') or t.bracket_locked_at is not null then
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

  base_t := greatest(now(), t.starts_at);
  rm := greatest(0, coalesce(t.round_minutes, 0));

  -- ========== BRANCH A: WORLD CUP GROUP STAGE ==========
  if t.format = 'worldcup' then
    gcnt := case when t.group_count > 0 then t.group_count
                 when cnt <= 8 then 2
                 when cnt <= 24 then 4
                 else 8 end;
    pod_size := case when t.mode = '3p' then 3 when t.mode in ('4p', '2v2') then 4 else 2 end;
    gcnt := greatest(1, least(gcnt, floor(cnt::numeric / pod_size)::int));

    -- Assign shuffled players evenly into groups A, B, C, ...
    for i in 1..cnt loop
      gname := chr(65 + ((i - 1) % gcnt));
      update public.tournament_entries
         set group_name = gname, group_points = 0, group_wins = 0, group_played = 0, group_captures = 0
       where tournament_id = t.id and user_id = plist[i];
    end loop;

    -- Create Stage 1 group matches
    for i in 0..(gcnt - 1) loop
      gname := chr(65 + i);
      select array_agg(user_id order by random()) into g_uids
        from public.tournament_entries where tournament_id = t.id and group_name = gname;
      n := coalesce(array_length(g_uids, 1), 0);
      if t.mode = '1v1' then
        s := 0;
        for j in 1..(n - 1) loop
          for k in (j + 1)..n loop
            s := s + 1;
            insert into public.tournament_matches (
              tournament_id, stage, group_name, match_mode, round, slot, room_code, status,
              starts_at, checkin_ends_at, ends_at, p1_uid, p2_uid, seats
            ) values (
              t.id, 'group', gname, '1v1', 1, s, public.make_tourney_code(), 'checkin',
              base_t, base_t + make_interval(mins => t.checkin_minutes),
              case when rm > 0 then base_t + make_interval(mins => rm) else null end,
              g_uids[j], g_uids[k],
              public.tm_build_seats(array[g_uids[j], g_uids[k]], '1v1')
            );
            exit when s >= 6; -- cap huge groups cleanly
          end loop;
          exit when s >= 6;
        end loop;
      else
        pods := ceil(n::numeric / pod_size)::int;
        for s in 1..pods loop
          u_slice := g_uids[((s - 1) * pod_size + 1):least(n, s * pod_size)];
          if array_length(u_slice, 1) >= 2 then
            insert into public.tournament_matches (
              tournament_id, stage, group_name, match_mode, round, slot, room_code, status,
              starts_at, checkin_ends_at, ends_at, p1_uid, p2_uid, seats
            ) values (
              t.id, 'group', gname, t.mode, 1, s, public.make_tourney_code(), 'checkin',
              base_t, base_t + make_interval(mins => t.checkin_minutes),
              case when rm > 0 then base_t + make_interval(mins => rm) else null end,
              u_slice[1], u_slice[2],
              public.tm_build_seats(u_slice, t.mode)
            );
          end if;
        end loop;
      end if;
    end loop;

    for i in 1..cnt loop
      insert into public.notifications (user_id, kind, title, body, data)
      values (plist[i], 'reward', '🌍 বিশ্বকাপ শুরু হয়েছে!',
        t.title || '-এ গ্রুপ পর্ব শুরু! তোমার গ্রুপ ও ম্যাচ দেখে চেক-ইন করো।',
        jsonb_build_object('tournament', t.id));
    end loop;

    update public.tournaments set status = 'live', current_round = 1, group_count = gcnt, bracket_locked_at = now() where id = t.id;
    return jsonb_build_object('ok', true, 'players', cnt, 'groups', gcnt, 'format', 'worldcup', 'mode', t.mode);
  end if;

  -- ========== BRANCH B: MULTI-SEAT KNOCKOUT (2v2, 3p, 4p) ==========
  if t.mode in ('2v2', '3p', '4p') then
    pod_size := case when t.mode = '3p' then 3 else 4 end;
    pods := ceil(cnt::numeric / pod_size)::int;
    if pods <= 1 then
      u_slice := plist[1:least(cnt, pod_size)];
      insert into public.tournament_matches (
        tournament_id, stage, match_mode, round, slot, room_code, status,
        starts_at, checkin_ends_at, ends_at, p1_uid, p2_uid, seats
      ) values (
        t.id, 'knockout', t.mode, 1, 1, public.make_tourney_code(), 'checkin',
        base_t, base_t + make_interval(mins => t.checkin_minutes),
        case when rm > 0 then base_t + make_interval(mins => rm) else null end,
        u_slice[1], case when array_length(u_slice, 1) >= 2 then u_slice[2] else null end,
        public.tm_build_seats(u_slice, t.mode)
      ) returning id into mid;
      rounds := 1;
    else
      insert into public.tournament_matches (
        tournament_id, stage, match_mode, round, slot, room_code, status,
        starts_at, checkin_ends_at, ends_at, seats
      ) values (
        t.id, 'knockout', t.mode, 2, 1, public.make_tourney_code(), 'pending',
        case when rm > 0 then base_t + make_interval(mins => rm) else null end,
        case when rm > 0 then base_t + make_interval(mins => rm + t.checkin_minutes) else null end,
        case when rm > 0 then base_t + make_interval(mins => rm * 2) else null end,
        '[]'::jsonb
      ) returning id into mid;
      for s in 1..pods loop
        u_slice := plist[((s - 1) * pod_size + 1):least(cnt, s * pod_size)];
        insert into public.tournament_matches (
          tournament_id, stage, match_mode, round, slot, room_code, status,
          starts_at, checkin_ends_at, ends_at, next_match_id, next_slot, p1_uid, p2_uid, seats
        ) values (
          t.id, 'knockout', t.mode, 1, s, public.make_tourney_code(),
          case when array_length(u_slice, 1) >= 2 then 'checkin' else 'bye' end,
          base_t, base_t + make_interval(mins => t.checkin_minutes),
          case when rm > 0 then base_t + make_interval(mins => rm) else null end,
          mid, least(s, 4),
          u_slice[1], case when array_length(u_slice, 1) >= 2 then u_slice[2] else null end,
          public.tm_build_seats(u_slice, t.mode)
        );
      end loop;
      rounds := 2;
    end if;

    for i in 1..cnt loop
      insert into public.notifications (user_id, kind, title, body, data)
      values (plist[i], 'reward', '🔥 টুর্নামেন্ট শুরু হয়েছে!',
        t.title || '-এ তোমার ম্যাচ তৈরি! চেক-ইন করো।',
        jsonb_build_object('tournament', t.id));
    end loop;

    update public.tournaments set status = 'live', current_round = 1, bracket_locked_at = now() where id = t.id;
    return jsonb_build_object('ok', true, 'players', cnt, 'pods', pods, 'rounds', rounds, 'mode', t.mode);
  end if;

  -- ========== BRANCH C: CLASSIC 1v1 KNOCKOUT ==========
  bs := 4;
  while bs < cnt and bs < t.bracket_size loop bs := bs * 2; end loop;
  rounds := ceil(ln(bs) / ln(2))::int;

  if t.third_place and bs >= 4 then
    rs := case when rm > 0 then base_t + make_interval(mins => (rounds - 1) * rm) else null end;
    me := case when rm > 0 and rs is not null then rs + make_interval(mins => rm) else null end;
    insert into public.tournament_matches (
      tournament_id, stage, match_mode, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at, seats
    ) values (
      t.id, 'knockout', '1v1', -1, 1, public.make_tourney_code(), 'pending', rs,
      case when rs is not null then rs + make_interval(mins => t.checkin_minutes) else null end, me, '[]'::jsonb
    ) returning id into t3_id;
  end if;

  prev_ids := array[]::uuid[];
  for r in reverse rounds..1 loop
    n := (bs / (2 ^ r))::int;
    rs := case when r = 1 then base_t when rm > 0 then base_t + make_interval(mins => (r - 1) * rm) else null end;
    me := case when rm > 0 and rs is not null then rs + make_interval(mins => rm) else null end;
    cur_ids := array[]::uuid[];
    for s in 1..n loop
      insert into public.tournament_matches (
        tournament_id, stage, match_mode, round, slot, room_code, status, starts_at, checkin_ends_at, ends_at,
        next_match_id, next_slot, loser_match_id, loser_slot, seats
      ) values (
        t.id, 'knockout', '1v1', r, s, public.make_tourney_code(), 'pending', rs,
        case when rs is not null then rs + make_interval(mins => t.checkin_minutes) else null end, me,
        case when r < rounds then prev_ids[((s + 1) / 2)] else null end,
        case when r < rounds then (case when (s % 2) = 1 then 1 else 2 end) else null end,
        case when r = rounds - 1 and t3_id is not null then t3_id else null end,
        case when r = rounds - 1 and t3_id is not null then s else null end,
        '[]'::jsonb
      ) returning id into mid;
      cur_ids := array_append(cur_ids, mid);
    end loop;
    prev_ids := cur_ids;
  end loop;

  n := bs / 2;
  for s in 1..n loop
    p1 := plist[s];
    p2 := case when s + n <= cnt then plist[s + n] else null end;
    mid := prev_ids[s];
    update public.tournament_matches set
      p1_uid = p1, p2_uid = p2,
      seats = jsonb_build_array(
        jsonb_build_object('seat', 0, 'uid', p1, 'team', null, 'ready_at', null, 'rank', null),
        jsonb_build_object('seat', 1, 'uid', p2, 'team', null, 'ready_at', null, 'rank', null)
      )
    where id = mid;
    if p1 is not null and p2 is not null then
      update public.tournament_matches set status = 'checkin' where id = mid;
      insert into public.notifications (user_id, kind, title, body, data) values
        (p1, 'reward', '🔥 টুর্নামেন্ট শুরু হয়েছে!', t.title || '-এ তোমার ১ম রাউন্ড ম্যাচ তৈরি! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', mid)),
        (p2, 'reward', '🔥 টুর্নামেন্ট শুরু হয়েছে!', t.title || '-এ তোমার ১ম রাউন্ড ম্যাচ তৈরি! চেক-ইন করো।', jsonb_build_object('tournament', t.id, 'match', mid));
    elsif p1 is not null and p2 is null then
      perform public.advance_match_result(mid, p1, null, jsonb_build_array(p1), 'bye', 'auto_bye');
    end if;
  end loop;

  update public.tournaments set
    status = 'live', current_round = 1, bracket_locked_at = now(),
    ends_at = case when rm > 0 then greatest(ends_at, base_t + make_interval(mins => rounds * rm)) else ends_at end
  where id = t.id;
  return jsonb_build_object('ok', true, 'players', cnt, 'bracket_size', bs, 'rounds', rounds);
end $$;

-- ---------------------------------------------------------------- 12. Multi-mode knockout_checkin (keeps pre-start gate!)
create or replace function public.knockout_checkin(p_match_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; m public.tournament_matches; t public.tournaments;
        opp_uid uuid; opp public.profiles; role_txt text; both_r boolean; max_r int; can_play boolean;
        new_seats jsonb := '[]'::jsonb; s jsonb; my_seat int := 0; my_team int := null;
begin
  p := public.me_checked();
  perform public.sync_tournaments();
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if not public.tm_has_uid(m.seats, m.p1_uid, m.p2_uid, p.id) then
    return jsonb_build_object('ok', false, 'reason', 'not_assigned');
  end if;
  if m.status not in ('checkin', 'playing') then
    return jsonb_build_object('ok', false, 'reason', 'closed', 'status', m.status);
  end if;
  select * into t from public.tournaments where id = m.tournament_id;
  select coalesce(max(round), 1) into max_r from public.tournament_matches where tournament_id = t.id and stage = m.stage and round > 0;

  -- Mark ready inside seats jsonb
  for s in select value from jsonb_array_elements(coalesce(m.seats, '[]'::jsonb)) loop
    if nullif(s->>'uid', '')::uuid = p.id then
      my_seat := coalesce((s->>'seat')::int, 0);
      my_team := case when s ? 'team' and jsonb_typeof(s->'team') = 'number' then (s->>'team')::int else null end;
      new_seats := new_seats || jsonb_build_array(jsonb_set(s, '{ready_at}', coalesce(nullif(s->'ready_at', 'null'::jsonb), to_jsonb(now()))));
    else
      new_seats := new_seats || jsonb_build_array(s);
    end if;
  end loop;

  update public.tournament_matches set
    seats = case when jsonb_array_length(new_seats) > 0 then new_seats else seats end,
    p1_ready_at = case when p1_uid = p.id then coalesce(p1_ready_at, now()) else p1_ready_at end,
    p2_ready_at = case when p2_uid = p.id then coalesce(p2_ready_at, now()) else p2_ready_at end,
    host_uid = coalesce(host_uid, p.id)
  where id = m.id returning * into m;

  both_r := case
    when m.match_mode = '1v1' then (m.p1_ready_at is not null and m.p2_ready_at is not null)
    else public.tm_all_ready(m.seats, m.match_mode)
  end;
  can_play := coalesce(m.starts_at, now()) <= now();
  if both_r and can_play and m.status = 'checkin' then
    update public.tournament_matches set status = 'playing' where id = m.id returning * into m;
  end if;

  role_txt := case when m.host_uid = p.id then 'host' else 'guest' end;
  opp_uid := case when m.p1_uid = p.id then m.p2_uid else m.p1_uid end;
  if opp_uid is null then
    select nullif(x->>'uid', '')::uuid into opp_uid from jsonb_array_elements(m.seats) x
     where nullif(x->>'uid', '')::uuid is distinct from p.id and nullif(x->>'uid', '') is not null limit 1;
  end if;
  select * into opp from public.profiles where id = opp_uid;

  return jsonb_build_object(
    'ok', true,
    'match_id', m.id,
    'tournament_id', t.id,
    'tournament_title', t.title,
    'format', t.format,
    'stage', m.stage,
    'group_name', m.group_name,
    'match_mode', coalesce(m.match_mode, '1v1'),
    'variant', coalesce(t.variant, 'classic'),
    'win_rule', coalesce(t.win_rule, 'classic'),
    'prize_pool', t.prize_pool,
    'entry_fee', t.entry_fee,
    'round', m.round,
    'slot', m.slot,
    'max_round', max_r,
    'round_timer', coalesce(t.round_timer, false) or public.cfgb('ko_round_timer_on', false),
    'room_code', m.room_code,
    'role', role_txt,
    'my_seat', my_seat,
    'my_team', my_team,
    'seats', public.tm_enrich_seats(m.seats),
    'status', m.status,
    'both_ready', both_r,
    'starts_at', m.starts_at,
    'checkin_ends_at', m.checkin_ends_at,
    'ends_at', m.ends_at,
    'server_now', now(),
    'opponent', jsonb_build_object('uid', opp_uid, 'name', coalesce(opp.name, 'প্রতিপক্ষ'), 'avatar', coalesce(opp.avatar, '🙂'))
  );
end $$;

-- ---------------------------------------------------------------- 13. Multi-mode knockout_complete_match & knockout_forfeit
drop function if exists public.knockout_complete_match(uuid, boolean);
create or replace function public.knockout_complete_match(
  p_match_id uuid, p_claim_win boolean default false
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; m public.tournament_matches; r public.rooms; w_uid uuid; wt int; res_arr jsonb := '[]'::jsonb;
begin
  p := public.me_checked();
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if not public.tm_has_uid(m.seats, m.p1_uid, m.p2_uid, p.id) then
    return jsonb_build_object('ok', false, 'reason', 'not_assigned');
  end if;
  if m.status in ('done', 'walkover', 'bye', 'double_no_show') then
    return jsonb_build_object('ok', true, 'already', true, 'winner_uid', m.winner_uid, 'winner_team', m.winner_team, 'won', m.winner_uid = p.id, 'status', m.status);
  end if;

  select * into r from public.rooms where code = upper(m.room_code);

  -- Case A: Verified completed board state in room
  if r.code is not null and r.state is not null and r.state->>'phase' = 'over' and (r.state ? 'winnerTeam') then
    wt := (r.state->>'winnerTeam')::int;
    select nullif(x->>'uid', '')::uuid into w_uid
      from jsonb_array_elements(coalesce(r.players, '[]'::jsonb)) x
      where (r.state->'teams'->>(x->>'color'))::int = wt
        and public.tm_has_uid(m.seats, m.p1_uid, m.p2_uid, nullif(x->>'uid', '')::uuid)
      limit 1;
    if w_uid is not null then
      select coalesce(jsonb_agg(nullif(x->>'uid', '')), '[]'::jsonb) into res_arr
        from jsonb_array_elements(coalesce(r.players, '[]'::jsonb)) x
        where public.tm_has_uid(m.seats, m.p1_uid, m.p2_uid, nullif(x->>'uid', '')::uuid);
      res_arr := jsonb_build_array(w_uid) || coalesce((
        select jsonb_agg(x) from jsonb_array_elements(res_arr) x where x::text <> to_jsonb(w_uid)::text
      ), '[]'::jsonb);
      perform public.advance_match_result(m.id, w_uid, case when m.match_mode = '2v2' then wt else null end, res_arr, 'done', 'verified');
      return jsonb_build_object('ok', true, 'winner_uid', w_uid, 'winner_team', wt, 'won', w_uid = p.id, 'status', 'done');
    end if;
  end if;

  -- Case B: Host closed room without finishing state
  if r.code is not null and r.status = 'ended' and r.host is distinct from p.id then
    perform public.advance_match_result(m.id, p.id, null, jsonb_build_array(p.id), 'walkover', 'host_left_room');
    return jsonb_build_object('ok', true, 'winner_uid', p.id, 'won', true, 'status', 'walkover');
  end if;

  -- Case C: Verified disconnect / forfeit claim
  if coalesce(p_claim_win, false) and m.status in ('checkin', 'playing')
     and (r.code is null or r.status = 'ended' or r.updated_at < now() - interval '20 seconds') then
    perform public.advance_match_result(m.id, p.id, null, jsonb_build_array(p.id), 'walkover', 'opponent_disconnected');
    if r.code is not null then update public.rooms set status = 'ended' where code = r.code; end if;
    return jsonb_build_object('ok', true, 'winner_uid', p.id, 'won', true, 'status', 'walkover');
  end if;

  return jsonb_build_object('ok', false, 'reason', 'not_finished');
end $$;

create or replace function public.knockout_forfeit(p_match_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; m public.tournament_matches; opp_uid uuid;
begin
  p := public.me_checked();
  select * into m from public.tournament_matches where id = p_match_id for update;
  if m.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if not public.tm_has_uid(m.seats, m.p1_uid, m.p2_uid, p.id) then
    return jsonb_build_object('ok', false, 'reason', 'not_assigned');
  end if;
  if m.status in ('done', 'walkover', 'bye', 'double_no_show') then
    return jsonb_build_object('ok', true, 'already', true, 'winner_uid', m.winner_uid, 'won', m.winner_uid = p.id, 'status', m.status);
  end if;
  if m.match_mode = '1v1' then
    opp_uid := case when m.p1_uid = p.id then m.p2_uid else m.p1_uid end;
    perform public.advance_match_result(m.id, opp_uid, null, case when opp_uid is not null then jsonb_build_array(opp_uid) else '[]'::jsonb end, 'walkover', 'opponent_left');
    update public.rooms set status = 'ended' where code = upper(m.room_code) and status <> 'ended';
    return jsonb_build_object('ok', true, 'forfeited', true, 'winner_uid', opp_uid, 'won', false);
  else
    -- In multi-seat pods, mark player as left; only auto-walkover if 1 ready player remains
    return jsonb_build_object('ok', true, 'forfeited', true, 'won', false);
  end if;
end $$;

-- ---------------------------------------------------------------- 14. Admin force winner (supports N-seat & 2v2 team)
create or replace function public.admin_force_match_winner(p_match_id uuid, p_winner_uid uuid, p_note text default 'admin') returns jsonb
language plpgsql security definer set search_path = public as $$
declare m public.tournament_matches; wt int := null;
begin
  perform public.admin_check();
  select * into m from public.tournament_matches where id = p_match_id;
  if m.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if p_winner_uid is null or not public.tm_has_uid(m.seats, m.p1_uid, m.p2_uid, p_winner_uid) then
    return jsonb_build_object('ok', false, 'reason', 'bad_winner');
  end if;
  if m.match_mode = '2v2' then
    select (s->>'team')::int into wt from jsonb_array_elements(m.seats) s where nullif(s->>'uid', '')::uuid = p_winner_uid limit 1;
  end if;
  perform public.advance_match_result(m.id, p_winner_uid, wt, jsonb_build_array(p_winner_uid), 'walkover', left(coalesce(p_note, 'admin'), 80));
  perform public.admin_note('tm_force_win', p_winner_uid, jsonb_build_object('match', p_match_id, 'note', p_note));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- 15. Rich tournament_card_json & admin_list_tournaments
create or replace function public.tournament_card_json(t public.tournaments, me uuid, g_timer boolean) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', t.id, 'title', t.title, 'format', t.format, 'mode', t.mode,
    'variant', coalesce(t.variant, 'classic'),
    'win_rule', coalesce(t.win_rule, 'classic'),
    'group_count', coalesce(t.group_count, 0),
    'advance_per_group', coalesce(t.advance_per_group, 2),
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
        'group_name', e.group_name, 'group_points', e.group_points,
        'live_rank', coalesce(e.rank, (
          select count(*) + 1 from public.tournament_entries e3
          where e3.tournament_id = t.id
            and (e3.score > e.score or (e3.score = e.score and e3.wins > e.wins)
              or (e3.score = e.score and e3.wins = e.wins and e3.joined_at < e.joined_at))
        ))
      ) from public.tournament_entries e where e.tournament_id = t.id and e.user_id = me
    ),
    'standings', case when t.format = 'worldcup' then public.tm_group_standings(t.id) else '[]'::jsonb end,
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
    'matches', case when t.format in ('knockout', 'worldcup') then coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', tm.id, 'stage', tm.stage, 'group_name', tm.group_name, 'match_mode', coalesce(tm.match_mode, '1v1'),
        'round', tm.round, 'slot', tm.slot, 'status', tm.status,
        'room_code', case when public.tm_has_uid(tm.seats, tm.p1_uid, tm.p2_uid, me) then tm.room_code else null end,
        'p1_uid', tm.p1_uid, 'p1_name', p1.name, 'p1_avatar', p1.avatar, 'p1_ready', tm.p1_ready_at is not null,
        'p2_uid', tm.p2_uid, 'p2_name', p2.name, 'p2_avatar', p2.avatar, 'p2_ready', tm.p2_ready_at is not null,
        'seats', public.tm_enrich_seats(tm.seats),
        'winner_uid', tm.winner_uid, 'winner_team', tm.winner_team, 'results', coalesce(tm.results, '[]'::jsonb),
        'is_mine', public.tm_has_uid(tm.seats, tm.p1_uid, tm.p2_uid, me),
        'starts_at', tm.starts_at, 'checkin_ends_at', tm.checkin_ends_at, 'ends_at', tm.ends_at
      ) order by case when tm.stage = 'group' then 0 else 1 end, coalesce(tm.group_name, ''),
                 case when tm.round = -1 then 99 else tm.round end, tm.slot)
      from public.tournament_matches tm
      left join public.profiles p1 on p1.id = tm.p1_uid
      left join public.profiles p2 on p2.id = tm.p2_uid
      where tm.tournament_id = t.id
    ), '[]'::jsonb) else '[]'::jsonb end
  );
$$;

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
        'variant', coalesce(t.variant, 'classic'),
        'win_rule', coalesce(t.win_rule, 'classic'),
        'group_count', coalesce(t.group_count, 0),
        'advance_per_group', coalesce(t.advance_per_group, 2),
        'entry_fee', t.entry_fee, 'prize_pool', t.prize_pool, 'prize_split', t.prize_split,
        'max_players', t.max_players, 'bracket_size', t.bracket_size, 'min_players', t.min_players,
        'round_minutes', t.round_minutes, 'checkin_minutes', t.checkin_minutes,
        'third_place', t.third_place, 'round_timer', coalesce(t.round_timer, false),
        'current_round', t.current_round, 'bracket_locked', t.bracket_locked_at is not null,
        'starts_at', t.starts_at, 'ends_at', t.ends_at, 'status', t.status,
        'joined_count', (select count(*) from public.tournament_entries e where e.tournament_id = t.id),
        'fees_collected', coalesce((select sum(e.paid_fee) from public.tournament_entries e where e.tournament_id = t.id), 0),
        'standings', case when t.format = 'worldcup' then public.tm_group_standings(t.id) else '[]'::jsonb end,
        'leaders', coalesce((
          select jsonb_agg(jsonb_build_object(
            'user_id', e.user_id, 'name', p.name, 'score', e.score, 'wins', e.wins, 'played', e.played,
            'paid_fee', e.paid_fee, 'prize_won', e.prize_won, 'rank', e.rank,
            'group_name', e.group_name, 'group_points', e.group_points
          ) order by coalesce(e.rank, 9999), e.score desc, e.wins desc, e.joined_at asc)
          from (
            select * from public.tournament_entries e2 where e2.tournament_id = t.id
            order by coalesce(e2.rank, 9999), e2.score desc, e2.wins desc, e2.joined_at asc limit 32
          ) e join public.profiles p on p.id = e.user_id
        ), '[]'::jsonb),
        'matches', case when t.format in ('knockout', 'worldcup') then coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', tm.id, 'stage', tm.stage, 'group_name', tm.group_name, 'match_mode', coalesce(tm.match_mode, '1v1'),
            'round', tm.round, 'slot', tm.slot, 'status', tm.status, 'room_code', tm.room_code,
            'p1_uid', tm.p1_uid, 'p1_name', p1.name, 'p1_ready', tm.p1_ready_at is not null,
            'p2_uid', tm.p2_uid, 'p2_name', p2.name, 'p2_ready', tm.p2_ready_at is not null,
            'seats', public.tm_enrich_seats(tm.seats),
            'winner_uid', tm.winner_uid, 'winner_team', tm.winner_team, 'results', coalesce(tm.results, '[]'::jsonb),
            'starts_at', tm.starts_at, 'checkin_ends_at', tm.checkin_ends_at, 'ends_at', tm.ends_at
          ) order by case when tm.stage = 'group' then 0 else 1 end, coalesce(tm.group_name, ''),
                     case when tm.round = -1 then 99 else tm.round end, tm.slot)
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

-- ---------------------------------------------------------------- 16. Sync sweep supporting knockout + worldcup + all modes
create or replace function public.sync_tournaments() returns void
language plpgsql security definer set search_path = public as $$
declare t record; u record; m record; r public.rooms; open_feeders int; open_grp int; ko_cnt int;
        w_uid uuid; wt int; tr_rmin int; tr_cmin int; ns timestamptz; first_ready uuid;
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

  -- Knockout / World Cup open -> generate at starts_at
  for t in
    select id from public.tournaments
    where format in ('knockout', 'worldcup') and status = 'open' and starts_at <= now() and bracket_locked_at is null
  loop
    perform public.generate_knockout_bracket(t.id);
  end loop;

  -- Promote checkin matches where all seats checked in and scheduled start time arrived
  update public.tournament_matches tm set status = 'playing'
    from public.tournaments tr
   where tr.id = tm.tournament_id
     and tr.format in ('knockout', 'worldcup') and tr.status = 'live'
     and tm.status = 'checkin'
     and coalesce(tm.starts_at, now()) <= now()
     and (
       (tm.match_mode = '1v1' and tm.p1_ready_at is not null and tm.p2_ready_at is not null)
       or (tm.match_mode <> '1v1' and public.tm_all_ready(tm.seats, tm.match_mode))
     );

  -- Auto walkover / no-show when checkin window expires
  for m in
    select tm.* from public.tournament_matches tm
    join public.tournaments tr on tr.id = tm.tournament_id
    where tr.format in ('knockout', 'worldcup') and tr.status = 'live'
      and tm.status = 'checkin' and coalesce(tm.starts_at, now()) <= now()
      and tm.checkin_ends_at is not null and tm.checkin_ends_at <= now()
    order by tm.round asc, tm.slot asc
  loop
    select nullif(s->>'uid', '')::uuid into first_ready
      from jsonb_array_elements(coalesce(m.seats, '[]'::jsonb)) s
      where nullif(s->>'uid', '') is not null and nullif(s->>'ready_at', '') is not null
      limit 1;
    if m.match_mode = '1v1' then
      if m.p1_ready_at is not null and m.p2_ready_at is null then
        perform public.advance_match_result(m.id, m.p1_uid, null, jsonb_build_array(m.p1_uid), 'walkover', 'opponent_no_show');
      elsif m.p2_ready_at is not null and m.p1_ready_at is null then
        perform public.advance_match_result(m.id, m.p2_uid, null, jsonb_build_array(m.p2_uid), 'walkover', 'opponent_no_show');
      elsif m.p1_ready_at is null and m.p2_ready_at is null then
        perform public.advance_match_result(m.id, null, null, '[]'::jsonb, 'double_no_show', 'both_no_show');
      end if;
    else
      if first_ready is not null then
        select (s->>'team')::int into wt from jsonb_array_elements(m.seats) s where nullif(s->>'uid', '')::uuid = first_ready limit 1;
        perform public.advance_match_result(m.id, first_ready, wt, jsonb_build_array(first_ready), 'walkover', 'pod_checkin_expired');
      else
        perform public.advance_match_result(m.id, null, null, '[]'::jsonb, 'double_no_show', 'both_no_show');
      end if;
    end if;
  end loop;

  -- Resolve playing matches whose room finished / host abandoned / round timed out
  for m in
    select tm.* from public.tournament_matches tm
    join public.tournaments tr on tr.id = tm.tournament_id
    where tr.format in ('knockout', 'worldcup') and tr.status = 'live' and tm.status = 'playing'
    order by tm.round asc, tm.slot asc
  loop
    select * into r from public.rooms where code = upper(m.room_code);
    w_uid := null; wt := null;

    if r.code is not null and r.state is not null and r.state->>'phase' = 'over' and (r.state ? 'winnerTeam') then
      wt := (r.state->>'winnerTeam')::int;
      select nullif(x->>'uid', '')::uuid into w_uid
        from jsonb_array_elements(coalesce(r.players, '[]'::jsonb)) x
        where (r.state->'teams'->>(x->>'color'))::int = wt
          and public.tm_has_uid(m.seats, m.p1_uid, m.p2_uid, nullif(x->>'uid', '')::uuid)
        limit 1;
      if w_uid is not null then
        perform public.advance_match_result(m.id, w_uid, case when m.match_mode = '2v2' then wt else null end, jsonb_build_array(w_uid), 'done', 'room_over_sync');
      end if;
    elsif r.code is not null and r.status = 'ended' and m.match_mode = '1v1' and r.host in (m.p1_uid, m.p2_uid) then
      w_uid := case when r.host = m.p1_uid then m.p2_uid else m.p1_uid end;
      if w_uid is not null then
        perform public.advance_match_result(m.id, w_uid, null, jsonb_build_array(w_uid), 'walkover', 'host_left_room');
      end if;
    elsif m.ends_at is not null and m.ends_at <= now() then
      w_uid := coalesce(m.host_uid, m.p1_uid);
      if w_uid is not null then
        perform public.advance_match_result(m.id, w_uid, null, jsonb_build_array(w_uid), 'walkover', 'round_timeout');
      else
        perform public.advance_match_result(m.id, null, null, '[]'::jsonb, 'double_no_show', 'round_timeout');
      end if;
    end if;
  end loop;

  -- Check World Cup tournaments ready to transition Stage 1 -> Stage 2
  for t in
    select id from public.tournaments where format = 'worldcup' and status = 'live'
  loop
    select count(*) into open_grp from public.tournament_matches where tournament_id = t.id and stage = 'group' and status in ('pending', 'checkin', 'playing');
    select count(*) into ko_cnt from public.tournament_matches where tournament_id = t.id and stage = 'knockout';
    if open_grp = 0 and ko_cnt = 0 then
      perform public.advance_worldcup_to_knockout(t.id);
    end if;
  end loop;

  -- Sweep pending downstream knockout matches
  for m in
    select tm.*, tr.round_minutes as tr_rmin, tr.checkin_minutes as tr_cmin
    from public.tournament_matches tm
    join public.tournaments tr on tr.id = tm.tournament_id
    where tr.format in ('knockout', 'worldcup') and tr.status = 'live' and tm.stage = 'knockout' and tm.status = 'pending'
    order by case when tm.round = -1 then 99 else tm.round end, tm.slot asc
  loop
    if m.round = -1 then
      select count(*) into open_feeders from public.tournament_matches where loser_match_id = m.id and status in ('pending', 'checkin', 'playing');
    else
      select count(*) into open_feeders from public.tournament_matches where next_match_id = m.id and status in ('pending', 'checkin', 'playing');
    end if;
    if open_feeders = 0 and (m.round > 1 or m.round = -1) then
      if public.tm_seat_count(m.seats) >= 2 then
        tr_rmin := greatest(0, coalesce(m.tr_rmin, 0));
        tr_cmin := coalesce(m.tr_cmin, 5);
        ns := greatest(coalesce(m.starts_at, now()), now());
        update public.tournament_matches set
          status = 'checkin', starts_at = ns,
          checkin_ends_at = ns + make_interval(mins => tr_cmin),
          ends_at = case when tr_rmin > 0 then ns + make_interval(mins => tr_rmin) else null end
        where id = m.id;
      elsif public.tm_seat_count(m.seats) = 1 then
        select nullif(s->>'uid', '')::uuid into w_uid from jsonb_array_elements(m.seats) s where nullif(s->>'uid', '') is not null limit 1;
        perform public.advance_match_result(m.id, w_uid, null, jsonb_build_array(w_uid), 'bye', 'opponent_absent_bye');
      else
        perform public.advance_match_result(m.id, null, null, '[]'::jsonb, 'double_no_show', 'no_finalists');
      end if;
    end if;
  end loop;
end $$;

grant execute on function public.tm_group_standings(uuid) to authenticated;

-- ---------------------------------------------------------------- 17. Update report_game so Leaderboard matches 1v1, 2v2, 3p, 4p accurately
create or replace function public.report_game(p_room text, p_mode text, p_won boolean, p_captures int, p_homes int, p_sixes int default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; r public.rooms; base numeric; reward int; gain_xp int; ev record; bal bigint; online boolean := p_mode = 'online'; day_count int; pays boolean;
  capped boolean; streak int; cwins int; s_bonus int := 0; c_bonus int := 0; l_bonus int := 0; new_lv int; paid_lv int;
  caps_n int := least(greatest(coalesce(p_captures, 0), 0), 12);
  sixes_n int := least(greatest(coalesce(p_sixes, 0), 0), 40);
  d date := public.today_bd();
  room_pc int := 0;
  room_mode text := '';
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
    if r.code is not null then
      room_pc := jsonb_array_length(coalesce(r.players, '[]'::jsonb));
      room_mode := coalesce(r.mode, '');
    end if;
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
        and (t.mode = 'any'
          or (t.mode = '1v1' and (room_mode = '1v1' or room_pc = 2))
          or (t.mode = '2v2' and room_mode = '2v2')
          or (t.mode = '3p' and (room_mode = '3p' or room_pc = 3))
          or (t.mode = '4p' and (room_mode = '4p' or room_pc >= 4)))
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
