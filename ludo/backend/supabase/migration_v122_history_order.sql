-- Ludo Adda v122: Order Profile Tournament History with live/open/ended before cancelled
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
    min(e.rank) filter (where e.rank is not null and e.rank > 0 and t.status <> 'cancelled')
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
        order by case t.status when 'live' then 1 when 'open' then 2 when 'ended' then 3 else 4 end,
                 coalesce(t.ends_at, t.starts_at) desc, t.starts_at desc)
      from (
        select t.*
        from public.tournaments t
        join public.tournament_entries e on e.tournament_id = t.id and e.user_id = me
        order by case t.status when 'live' then 1 when 'open' then 2 when 'ended' then 3 else 4 end,
                 coalesce(t.ends_at, t.starts_at) desc, t.starts_at desc
        limit lim
      ) t
    ), '[]'::jsonb)
  );
end $$;
