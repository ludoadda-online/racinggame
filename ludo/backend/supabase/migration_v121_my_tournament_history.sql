-- Ludo Adda v121: Active-only tournaments_list + Profile my_tournament_history RPC
-- Safe, idempotent migration. Runs via Supabase Management API (ludo-db.yml) or SQL Editor.

-- Shared JSON serializer for player-facing tournament cards (live + history)
create or replace function public.tournament_card_json(t public.tournaments, me uuid, g_timer boolean) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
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
  );
$$;

-- Active tournaments only (ended tournaments move to Profile -> Tournament History)
create or replace function public.tournaments_list() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid(); g_timer boolean; h_cnt int;
begin
  if me is null then raise exception 'not signed in'; end if;
  perform public.sync_tournaments();
  g_timer := public.cfgb('ko_round_timer_on', false);
  select count(*) into h_cnt
  from public.tournament_entries e
  join public.tournaments t on t.id = e.tournament_id
  where e.user_id = me;

  return jsonb_build_object(
    'ok', true,
    'on', public.cfgb('tournaments_enabled', true),
    'ko_round_timer_on', g_timer,
    'server_now', now(),
    'history_count', coalesce(h_cnt, 0),
    'items', coalesce((
      select jsonb_agg(public.tournament_card_json(t, me, g_timer)
        order by case t.status when 'live' then 1 when 'open' then 2 else 3 end, t.starts_at asc)
      from public.tournaments t
      where t.status in ('open', 'live')
    ), '[]'::jsonb)
  );
end $$;

-- Player's own joined tournament history + career summary for Profile -> Tournament History
create or replace function public.my_tournament_history(p_limit int default 20) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid(); g_timer boolean; lim int;
        s_total int := 0; s_ended int := 0; s_coins bigint := 0; s_pod int := 0; s_best int := null;
begin
  if me is null then raise exception 'not signed in'; end if;
  perform public.sync_tournaments();
  g_timer := public.cfgb('ko_round_timer_on', false);
  lim := least(greatest(coalesce(p_limit, 20), 1), 50);

  select
    count(*),
    count(*) filter (where t.status = 'ended'),
    coalesce(sum(coalesce(e.prize_won, 0)), 0),
    count(*) filter (where (e.rank between 1 and 3) or coalesce(e.prize_won, 0) > 0),
    min(e.rank) filter (where e.rank is not null and e.rank > 0)
  into s_total, s_ended, s_coins, s_pod, s_best
  from public.tournament_entries e
  join public.tournaments t on t.id = e.tournament_id
  where e.user_id = me;

  return jsonb_build_object(
    'ok', true,
    'ko_round_timer_on', g_timer,
    'server_now', now(),
    'summary', jsonb_build_object(
      'total', coalesce(s_total, 0),
      'ended', coalesce(s_ended, 0),
      'won_coins', coalesce(s_coins, 0),
      'podiums', coalesce(s_pod, 0),
      'best_rank', s_best
    ),
    'items', coalesce((
      select jsonb_agg(public.tournament_card_json(t, me, g_timer)
        order by coalesce(t.ends_at, t.starts_at) desc, t.starts_at desc)
      from (
        select t.*
        from public.tournaments t
        join public.tournament_entries e on e.tournament_id = t.id and e.user_id = me
        order by coalesce(t.ends_at, t.starts_at) desc, t.starts_at desc
        limit lim
      ) t
    ), '[]'::jsonb)
  );
end $$;

revoke all on function public.tournament_card_json(public.tournaments, uuid, boolean) from public;
grant execute on function public.my_tournament_history(int) to authenticated;
