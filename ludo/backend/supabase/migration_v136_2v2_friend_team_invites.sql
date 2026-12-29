-- Ludo Adda v136: 2v2 Friend Team Invite System + Full Admin Panel Control
-- Safe, idempotent migration. Keeps existing solo 2v2 / 1v1 / 3p / 4p / World Cup flows intact.

-- ---------------------------------------------------------------- 1. Global config + per-tournament toggle
insert into public.app_config (key, value, note) values
  ('tourney_team_invite_on', 'true'::jsonb, '2v2 টুর্নামেন্টে বন্ধু ইনভাইট করে টিম বানানোর সিস্টেম চালু/বন্ধ')
on conflict (key) do nothing;

alter table public.tournaments
  add column if not exists allow_team_invite boolean not null default true;

-- ---------------------------------------------------------------- 2. Team invites table
create table if not exists public.tournament_team_invites (
  id uuid primary key default gen_random_uuid(),
  tournament_id uuid not null references public.tournaments on delete cascade,
  from_uid uuid not null references public.profiles on delete cascade,
  to_uid uuid not null references public.profiles on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'cancelled', 'expired')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '24 hours'),
  check (from_uid <> to_uid)
);
create index if not exists tti_to_pending on public.tournament_team_invites (to_uid, status, created_at desc);
create index if not exists tti_tid_status on public.tournament_team_invites (tournament_id, status);
alter table public.tournament_team_invites enable row level security;

-- ---------------------------------------------------------------- 3. Admin global toggle RPC
create or replace function public.admin_set_team_invite(p_on boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_check();
  insert into public.app_config (key, value, note)
  values ('tourney_team_invite_on', to_jsonb(coalesce(p_on, false)), '2v2 টুর্নামেন্টে বন্ধু ইনভাইট করে টিম বানানোর সিস্টেম')
  on conflict (key) do update set value = to_jsonb(coalesce(p_on, false));
  perform public.admin_note('tourney_team_invite', null, jsonb_build_object('on', coalesce(p_on, false)));
  return jsonb_build_object('ok', true, 'on', coalesce(p_on, false));
end $$;

-- ---------------------------------------------------------------- 4. Helper: send team invite (auto-joins sender if needed)
create or replace function public.send_tourney_team_invite(p_tid uuid, p_to_uid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; t public.tournaments; e_from public.tournament_entries; e_to public.tournament_entries;
        is_fr boolean; cnt int; bal bigint; inv_id uuid;
begin
  p := public.me_checked();
  perform public.sync_tournaments();
  if p_to_uid is null or p_to_uid = p.id then return jsonb_build_object('ok', false, 'reason', 'bad_target'); end if;
  if not public.cfgb('tourney_team_invite_on', true) then return jsonb_build_object('ok', false, 'reason', 'global_off'); end if;

  select * into t from public.tournaments where id = p_tid for update;
  if t.id is null or t.status <> 'open' or t.bracket_locked_at is not null then
    return jsonb_build_object('ok', false, 'reason', 'closed');
  end if;
  if t.mode <> '2v2' then return jsonb_build_object('ok', false, 'reason', 'not_2v2'); end if;
  if not coalesce(t.allow_team_invite, true) then return jsonb_build_object('ok', false, 'reason', 'invite_off'); end if;

  select exists (
    select 1 from public.friendships
    where status = 'accepted'
      and least(requester, addressee) = least(p.id, p_to_uid)
      and greatest(requester, addressee) = greatest(p.id, p_to_uid)
  ) into is_fr;
  if not is_fr then return jsonb_build_object('ok', false, 'reason', 'not_friend'); end if;

  select * into e_from from public.tournament_entries where tournament_id = t.id and user_id = p.id;
  if e_from.user_id is null then
    select count(*) into cnt from public.tournament_entries where tournament_id = t.id;
    if cnt >= t.max_players then return jsonb_build_object('ok', false, 'reason', 'full'); end if;
    if p.coins < t.entry_fee then return jsonb_build_object('ok', false, 'reason', 'coins', 'need', t.entry_fee - p.coins); end if;
    bal := case when t.entry_fee > 0 then public.add_coins(p.id, -t.entry_fee, 'tournament_entry', t.id::text) else p.coins end;
    insert into public.tournament_entries (tournament_id, user_id, paid_fee) values (t.id, p.id, t.entry_fee) returning * into e_from;
  else
    bal := p.coins;
  end if;

  if e_from.partner_uid is not null then return jsonb_build_object('ok', false, 'reason', 'already_teamed'); end if;

  select * into e_to from public.tournament_entries where tournament_id = t.id and user_id = p_to_uid;
  if e_to.user_id is not null and e_to.partner_uid is not null then
    return jsonb_build_object('ok', false, 'reason', 'friend_teamed');
  end if;

  -- Cancel previous outgoing pending invites by this sender for the same tournament
  update public.tournament_team_invites
     set status = 'cancelled'
   where tournament_id = t.id and from_uid = p.id and status = 'pending';

  insert into public.tournament_team_invites (tournament_id, from_uid, to_uid, status, expires_at)
  values (t.id, p.id, p_to_uid, 'pending', least(t.starts_at, now() + interval '24 hours'))
  returning id into inv_id;

  insert into public.notifications (user_id, from_user, kind, title, body, data)
  values (
    p_to_uid, p.id, 'invite', '🤝 2v2 টিম ইনভাইট!',
    p.name || ' তোমাকে "' || t.title || '"-এ নিজের টিমমেট হতে ডাকছে!',
    jsonb_build_object('tournament', t.id, 'invite', inv_id, 'route', 'tournaments')
  );

  return jsonb_build_object('ok', true, 'invite_id', inv_id, 'coins', bal);
end $$;

-- ---------------------------------------------------------------- 5. Respond (Accept / Decline) & Cancel team invite
create or replace function public.respond_tourney_team_invite(p_invite_id uuid, p_accept boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles; inv public.tournament_team_invites; t public.tournaments;
        e_from public.tournament_entries; e_to public.tournament_entries;
        cnt int; bal bigint; next_tno int;
begin
  p := public.me_checked();
  perform public.sync_tournaments();
  select * into inv from public.tournament_team_invites where id = p_invite_id for update;
  if inv.id is null or inv.to_uid <> p.id then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if inv.status <> 'pending' then return jsonb_build_object('ok', false, 'reason', 'expired'); end if;

  if not coalesce(p_accept, false) then
    update public.tournament_team_invites set status = 'declined' where id = inv.id;
    return jsonb_build_object('ok', true, 'declined', true);
  end if;

  select * into t from public.tournaments where id = inv.tournament_id for update;
  if t.id is null or t.status <> 'open' or t.bracket_locked_at is not null or t.mode <> '2v2'
     or not coalesce(t.allow_team_invite, true) or not public.cfgb('tourney_team_invite_on', true) then
    update public.tournament_team_invites set status = 'expired' where id = inv.id;
    return jsonb_build_object('ok', false, 'reason', 'closed');
  end if;

  select * into e_from from public.tournament_entries where tournament_id = t.id and user_id = inv.from_uid for update;
  if e_from.user_id is null or e_from.partner_uid is not null then
    update public.tournament_team_invites set status = 'expired' where id = inv.id;
    return jsonb_build_object('ok', false, 'reason', 'sender_unavailable');
  end if;

  select * into e_to from public.tournament_entries where tournament_id = t.id and user_id = p.id for update;
  if e_to.user_id is not null and e_to.partner_uid is not null then
    return jsonb_build_object('ok', false, 'reason', 'already_teamed');
  end if;

  if e_to.user_id is null then
    select count(*) into cnt from public.tournament_entries where tournament_id = t.id;
    if cnt >= t.max_players then return jsonb_build_object('ok', false, 'reason', 'full'); end if;
    if p.coins < t.entry_fee then return jsonb_build_object('ok', false, 'reason', 'coins', 'need', t.entry_fee - p.coins); end if;
    bal := case when t.entry_fee > 0 then public.add_coins(p.id, -t.entry_fee, 'tournament_entry', t.id::text) else p.coins end;
    insert into public.tournament_entries (tournament_id, user_id, paid_fee) values (t.id, p.id, t.entry_fee);
  else
    bal := p.coins;
  end if;

  select coalesce(max(team_no), 0) + 1 into next_tno from public.tournament_entries where tournament_id = t.id;
  update public.tournament_entries set partner_uid = p.id, team_no = next_tno
   where tournament_id = t.id and user_id = inv.from_uid;
  update public.tournament_entries set partner_uid = inv.from_uid, team_no = next_tno
   where tournament_id = t.id and user_id = p.id;

  update public.tournament_team_invites set status = 'accepted' where id = inv.id;
  update public.tournament_team_invites
     set status = 'cancelled'
   where tournament_id = t.id and status = 'pending' and id <> inv.id
     and (from_uid in (p.id, inv.from_uid) or to_uid in (p.id, inv.from_uid));

  insert into public.notifications (user_id, from_user, kind, title, body, data)
  values (
    inv.from_uid, p.id, 'reward', '🤝 তোমার 2v2 টিম তৈরি!',
    p.name || ' তোমার ইনভাইট গ্রহণ করেছে! তোমরা "' || t.title || '"-এ একই টিমে খেলবে।',
    jsonb_build_object('tournament', t.id, 'route', 'tournaments')
  );

  return jsonb_build_object('ok', true, 'accepted', true, 'coins', bal, 'team_no', next_tno);
end $$;

create or replace function public.cancel_tourney_team_invite(p_invite_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles;
begin
  p := public.me_checked();
  update public.tournament_team_invites set status = 'cancelled'
   where id = p_invite_id and from_uid = p.id and status = 'pending';
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.my_tourney_team_invites() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', inv.id,
      'tournament_id', t.id,
      'tournament_title', t.title,
      'entry_fee', t.entry_fee,
      'prize_pool', t.prize_pool,
      'starts_at', t.starts_at,
      'from_uid', inv.from_uid,
      'from_name', pf.name,
      'from_avatar', coalesce(pf.avatar, '🙂'),
      'already_joined', exists (select 1 from public.tournament_entries e where e.tournament_id = t.id and e.user_id = auth.uid())
    ) order by inv.created_at desc)
    from public.tournament_team_invites inv
    join public.tournaments t on t.id = inv.tournament_id
    join public.profiles pf on pf.id = inv.from_uid
    where inv.to_uid = auth.uid()
      and inv.status = 'pending'
      and t.status = 'open'
      and t.bracket_locked_at is null
      and t.mode = '2v2'
      and coalesce(t.allow_team_invite, true)
      and public.cfgb('tourney_team_invite_on', true)
  ), '[]'::jsonb);
$$;

-- ---------------------------------------------------------------- 6. Update leave_tournament to unlink partner cleanly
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

  if e.partner_uid is not null then
    update public.tournament_entries set partner_uid = null, team_no = null
     where tournament_id = t.id and user_id = e.partner_uid;
    insert into public.notifications (user_id, from_user, kind, title, body, data)
    values (e.partner_uid, p.id, 'admin', 'টিমমেট বের হয়েছে',
      p.name || ' "' || t.title || '" থেকে বের হয়ে গেছে। তুমি নতুন বন্ধুকে ইনভাইট করতে পারো বা অটো টিম হবে।',
      jsonb_build_object('tournament', t.id, 'route', 'tournaments'));
  end if;

  update public.tournament_team_invites set status = 'cancelled'
   where tournament_id = t.id and status = 'pending' and (from_uid = p.id or to_uid = p.id);

  delete from public.tournament_entries where tournament_id = t.id and user_id = p.id;
  if e.paid_fee > 0 then
    bal := public.add_coins(p.id, e.paid_fee, 'tournament_refund', t.id::text);
  else
    bal := p.coins;
  end if;
  return jsonb_build_object('ok', true, 'coins', bal);
end $$;

-- ---------------------------------------------------------------- 7. Admin manual pair / unpair RPCs
create or replace function public.admin_pair_tourney_team(p_tid uuid, p_u1 uuid, p_u2 uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; e1 public.tournament_entries; e2 public.tournament_entries; next_tno int;
begin
  perform public.admin_check();
  if p_u1 is null or p_u2 is null or p_u1 = p_u2 then return jsonb_build_object('ok', false, 'reason', 'bad_players'); end if;
  select * into t from public.tournaments where id = p_tid for update;
  if t.id is null or t.bracket_locked_at is not null or t.mode <> '2v2' then
    return jsonb_build_object('ok', false, 'reason', 'cannot_pair');
  end if;
  select * into e1 from public.tournament_entries where tournament_id = t.id and user_id = p_u1;
  select * into e2 from public.tournament_entries where tournament_id = t.id and user_id = p_u2;
  if e1.user_id is null or e2.user_id is null then return jsonb_build_object('ok', false, 'reason', 'not_joined'); end if;

  -- Clean up any previous partner links on either side
  update public.tournament_entries set partner_uid = null, team_no = null
   where tournament_id = t.id and (partner_uid in (p_u1, p_u2) or user_id in (p_u1, p_u2));

  select coalesce(max(team_no), 0) + 1 into next_tno from public.tournament_entries where tournament_id = t.id;
  update public.tournament_entries set partner_uid = p_u2, team_no = next_tno where tournament_id = t.id and user_id = p_u1;
  update public.tournament_entries set partner_uid = p_u1, team_no = next_tno where tournament_id = t.id and user_id = p_u2;
  update public.tournament_team_invites set status = 'cancelled'
   where tournament_id = t.id and status = 'pending' and (from_uid in (p_u1, p_u2) or to_uid in (p_u1, p_u2));

  perform public.admin_note('tm_pair_team', p_u1, jsonb_build_object('tid', p_tid, 'partner', p_u2, 'team_no', next_tno));
  return jsonb_build_object('ok', true, 'team_no', next_tno);
end $$;

create or replace function public.admin_unpair_tourney_team(p_tid uuid, p_uid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; e public.tournament_entries;
begin
  perform public.admin_check();
  select * into t from public.tournaments where id = p_tid for update;
  if t.id is null or t.bracket_locked_at is not null then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  select * into e from public.tournament_entries where tournament_id = t.id and user_id = p_uid;
  if e.user_id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  update public.tournament_entries set partner_uid = null, team_no = null
   where tournament_id = t.id and (user_id = p_uid or user_id = e.partner_uid);
  perform public.admin_note('tm_unpair_team', p_uid, jsonb_build_object('tid', p_tid));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- 8. Helper: build locked 2v2 seat ordering [a1, b1, a2, b2]
create or replace function public.tm_order_2v2_players(p_tid uuid, p_uids uuid[]) returns uuid[]
language plpgsql stable security definer set search_path = public as $$
declare rec record; used uuid[] := array[]::uuid[]; solos uuid[] := array[]::uuid[];
        duos jsonb := '[]'::jsonb; d_arr jsonb := '[]'::jsonb; out_u uuid[] := array[]::uuid[];
        i int; n int; d1 jsonb; d2 jsonb;
begin
  -- First gather all locked pairs within p_uids
  for rec in
    select user_id, partner_uid from public.tournament_entries
     where tournament_id = p_tid and user_id = any(p_uids) and partner_uid = any(p_uids)
     order by team_no asc nulls last, random()
  loop
    if rec.user_id = any(used) or rec.partner_uid = any(used) then continue; end if;
    used := array_append(used, rec.user_id);
    used := array_append(used, rec.partner_uid);
    duos := duos || jsonb_build_array(jsonb_build_array(rec.user_id, rec.partner_uid));
  end loop;

  -- Gather remaining solo players and pair them randomly
  for i in 1..coalesce(array_length(p_uids, 1), 0) loop
    if not (p_uids[i] = any(used)) then
      solos := array_append(solos, p_uids[i]);
    end if;
  end loop;
  i := 1;
  while i <= coalesce(array_length(solos, 1), 0) loop
    if i + 1 <= array_length(solos, 1) then
      duos := duos || jsonb_build_array(jsonb_build_array(solos[i], solos[i + 1]));
      i := i + 2;
    else
      duos := duos || jsonb_build_array(jsonb_build_array(solos[i]));
      i := i + 1;
    end if;
  end loop;

  -- Shuffle duos order
  select coalesce(jsonb_agg(val order by random()), '[]'::jsonb) into d_arr from jsonb_array_elements(duos) val;
  n := jsonb_array_length(d_arr);
  i := 0;
  while i < n loop
    d1 := d_arr->i;
    d2 := case when i + 1 < n then d_arr->(i + 1) else null end;
    -- Interleave [a1, b1, a2, b2] so tm_build_seats puts a1+a2 on team 0 and b1+b2 on team 1!
    if d2 is not null then
      if d1->>0 is not null then out_u := array_append(out_u, (d1->>0)::uuid); end if;
      if d2->>0 is not null then out_u := array_append(out_u, (d2->>0)::uuid); end if;
      if jsonb_array_length(d1) >= 2 then out_u := array_append(out_u, (d1->>1)::uuid); end if;
      if jsonb_array_length(d2) >= 2 then out_u := array_append(out_u, (d2->>1)::uuid); end if;
    else
      if d1->>0 is not null then out_u := array_append(out_u, (d1->>0)::uuid); end if;
      if jsonb_array_length(d1) >= 2 then out_u := array_append(out_u, (d1->>1)::uuid); end if;
    end if;
    i := i + 2;
  end loop;
  return out_u;
end $$;

-- ---------------------------------------------------------------- 9. Update generate_knockout_bracket to keep 2v2 friend teams locked!
create or replace function public.generate_knockout_bracket(p_tid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.tournaments; plist uuid[]; cnt int; bs int; rounds int; r int; s int; n int;
        mid uuid; prev_ids uuid[]; cur_ids uuid[]; t3_id uuid; base_t timestamptz; rs timestamptz; me timestamptz;
        p1 uuid; p2 uuid; i int; j int; refund_r record; refunded int := 0; rm int;
        gcnt int; gname text; g_uids uuid[]; pod_size int; pods int; u_slice uuid[]; k int;
        p_rec record; used_g uuid[] := array[]::uuid[]; gi int := 0;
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

  -- Cancel any still-pending team invites when locking
  update public.tournament_team_invites set status = 'expired' where tournament_id = t.id and status = 'pending';

  -- ========== BRANCH A: WORLD CUP GROUP STAGE ==========
  if t.format = 'worldcup' then
    gcnt := case when t.group_count > 0 then t.group_count
                 when cnt <= 8 then 2
                 when cnt <= 24 then 4
                 else 8 end;
    pod_size := case when t.mode = '3p' then 3 when t.mode in ('4p', '2v2') then 4 else 2 end;
    gcnt := greatest(1, least(gcnt, floor(cnt::numeric / pod_size)::int));

    if t.mode = '2v2' then
      -- Assign locked partner pairs to the SAME group first!
      for p_rec in
        select user_id, partner_uid from public.tournament_entries
         where tournament_id = t.id and partner_uid is not null order by team_no asc nulls last, random()
      loop
        if p_rec.user_id = any(used_g) or p_rec.partner_uid = any(used_g) then continue; end if;
        gname := chr(65 + (gi % gcnt));
        update public.tournament_entries set group_name = gname, group_points = 0, group_wins = 0, group_played = 0, group_captures = 0
         where tournament_id = t.id and user_id in (p_rec.user_id, p_rec.partner_uid);
        used_g := array_append(used_g, p_rec.user_id);
        used_g := array_append(used_g, p_rec.partner_uid);
        gi := gi + 1;
      end loop;
      for i in 1..cnt loop
        if not (plist[i] = any(used_g)) then
          gname := chr(65 + (gi % gcnt));
          update public.tournament_entries set group_name = gname, group_points = 0, group_wins = 0, group_played = 0, group_captures = 0
           where tournament_id = t.id and user_id = plist[i];
          gi := gi + 1;
        end if;
      end loop;
    else
      for i in 1..cnt loop
        gname := chr(65 + ((i - 1) % gcnt));
        update public.tournament_entries
           set group_name = gname, group_points = 0, group_wins = 0, group_played = 0, group_captures = 0
         where tournament_id = t.id and user_id = plist[i];
      end loop;
    end if;

    for i in 0..(gcnt - 1) loop
      gname := chr(65 + i);
      select array_agg(user_id order by random()) into g_uids
        from public.tournament_entries where tournament_id = t.id and group_name = gname;
      if t.mode = '2v2' then g_uids := public.tm_order_2v2_players(t.id, g_uids); end if;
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
            exit when s >= 6;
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

  -- ========== BRANCH B: MULTI-SEAT KNOCKOUT (2v2 with locked teams, 3p, 4p) ==========
  if t.mode in ('2v2', '3p', '4p') then
    if t.mode = '2v2' then plist := public.tm_order_2v2_players(t.id, plist); cnt := coalesce(array_length(plist, 1), 0); end if;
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

-- ---------------------------------------------------------------- 10. Drop old 21-arg admin_save_tournament & add p_allow_team_invite
drop function if exists public.admin_save_tournament(
  uuid, text, text, int, int, jsonb, int, timestamptz, timestamptz, text, text, int, int, int, int, boolean, boolean, text, text, int, int
);
create or replace function public.admin_save_tournament(
  p_id uuid, p_title text, p_mode text, p_entry_fee int, p_prize_pool int,
  p_prize_split jsonb, p_max_players int, p_starts_at timestamptz, p_ends_at timestamptz, p_status text,
  p_format text default 'leaderboard', p_bracket_size int default 8, p_min_players int default 4,
  p_round_minutes int default 0, p_checkin_minutes int default 5, p_third_place boolean default true,
  p_round_timer boolean default false,
  p_variant text default 'classic', p_win_rule text default 'classic',
  p_group_count int default 0, p_advance_per_group int default 2,
  p_allow_team_invite boolean default true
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
      variant, win_rule, group_count, advance_per_group, allow_team_invite
    ) values (
      btrim(left(p_title, 100)), md, greatest(0, p_entry_fee), greatest(0, p_prize_pool),
      coalesce(p_prize_split, '[50,30,20]'::jsonb), mp, p_starts_at, p_ends_at, p_status,
      fmt, bs, least(greatest(2, p_min_players), bs), rmin, p_checkin_minutes, coalesce(p_third_place, true), coalesce(p_round_timer, false),
      var_t, win_t, gc, apg, coalesce(p_allow_team_invite, true)
    ) returning id into tid;
  else
    update public.tournaments set
      title = btrim(left(p_title, 100)), mode = md, entry_fee = greatest(0, p_entry_fee),
      prize_pool = greatest(0, p_prize_pool), prize_split = coalesce(p_prize_split, prize_split),
      max_players = mp, starts_at = p_starts_at, ends_at = p_ends_at, status = p_status,
      format = fmt, bracket_size = bs, min_players = least(greatest(2, p_min_players), bs),
      round_minutes = rmin, checkin_minutes = p_checkin_minutes, third_place = coalesce(p_third_place, true),
      round_timer = coalesce(p_round_timer, false),
      variant = var_t, win_rule = win_t, group_count = gc, advance_per_group = apg,
      allow_team_invite = coalesce(p_allow_team_invite, true)
    where id = p_id and status not in ('ended', 'cancelled') and bracket_locked_at is null
    returning id into tid;
  end if;
  if tid is null then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  perform public.admin_note('tournament', null, jsonb_build_object(
    'id', tid, 'title', p_title, 'format', fmt, 'mode', md, 'allow_team_invite', coalesce(p_allow_team_invite, true)
  ));
  return jsonb_build_object('ok', true, 'id', tid);
end $$;

-- ---------------------------------------------------------------- 11. Enrich tournament_card_json, tournaments_list & admin_list_tournaments
create or replace function public.tournament_card_json(t public.tournaments, me uuid, g_timer boolean) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', t.id, 'title', t.title, 'format', t.format, 'mode', t.mode,
    'variant', coalesce(t.variant, 'classic'),
    'win_rule', coalesce(t.win_rule, 'classic'),
    'group_count', coalesce(t.group_count, 0),
    'advance_per_group', coalesce(t.advance_per_group, 2),
    'allow_team_invite', (t.mode = '2v2') and coalesce(t.allow_team_invite, true) and public.cfgb('tourney_team_invite_on', true),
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
        'team_no', e.team_no, 'partner_uid', e.partner_uid, 'partner_name', pr.name,
        'live_rank', coalesce(e.rank, (
          select count(*) + 1 from public.tournament_entries e3
          where e3.tournament_id = t.id
            and (e3.score > e.score or (e3.score = e.score and e3.wins > e.wins)
              or (e3.score = e.score and e3.wins = e.wins and e3.joined_at < e.joined_at))
        ))
      )
      from public.tournament_entries e
      left join public.profiles pr on pr.id = e.partner_uid
      where e.tournament_id = t.id and e.user_id = me
    ),
    'my_team_invite_out', (
      select jsonb_build_object('id', inv.id, 'to_uid', inv.to_uid, 'to_name', pr.name)
      from public.tournament_team_invites inv
      join public.profiles pr on pr.id = inv.to_uid
      where inv.tournament_id = t.id and inv.from_uid = me and inv.status = 'pending'
      order by inv.created_at desc limit 1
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
    'tourney_team_invite_on', public.cfgb('tourney_team_invite_on', true),
    'server_now', now(),
    'history_count', coalesce(h_cnt, 0),
    'team_invites', public.my_tourney_team_invites(),
    'items', coalesce((
      select jsonb_agg(public.tournament_card_json(t, me, g_timer)
        order by case t.status when 'live' then 1 when 'open' then 2 else 3 end, t.starts_at asc)
      from public.tournaments t
      where t.status in ('open', 'live')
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
    'tourney_team_invite_on', public.cfgb('tourney_team_invite_on', true),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id, 'title', t.title, 'format', t.format, 'mode', t.mode,
        'variant', coalesce(t.variant, 'classic'),
        'win_rule', coalesce(t.win_rule, 'classic'),
        'group_count', coalesce(t.group_count, 0),
        'advance_per_group', coalesce(t.advance_per_group, 2),
        'allow_team_invite', coalesce(t.allow_team_invite, true),
        'entry_fee', t.entry_fee, 'prize_pool', t.prize_pool, 'prize_split', t.prize_split,
        'max_players', t.max_players, 'bracket_size', t.bracket_size, 'min_players', t.min_players,
        'round_minutes', t.round_minutes, 'checkin_minutes', t.checkin_minutes,
        'third_place', t.third_place, 'round_timer', coalesce(t.round_timer, false),
        'current_round', t.current_round, 'bracket_locked', t.bracket_locked_at is not null,
        'starts_at', t.starts_at, 'ends_at', t.ends_at, 'status', t.status,
        'joined_count', (select count(*) from public.tournament_entries e where e.tournament_id = t.id),
        'fees_collected', coalesce((select sum(e.paid_fee) from public.tournament_entries e where e.tournament_id = t.id), 0),
        'pending_team_invites', (select count(*) from public.tournament_team_invites inv where inv.tournament_id = t.id and inv.status = 'pending'),
        'standings', case when t.format = 'worldcup' then public.tm_group_standings(t.id) else '[]'::jsonb end,
        'leaders', coalesce((
          select jsonb_agg(jsonb_build_object(
            'user_id', e.user_id, 'name', p.name, 'score', e.score, 'wins', e.wins, 'played', e.played,
            'paid_fee', e.paid_fee, 'prize_won', e.prize_won, 'rank', e.rank,
            'group_name', e.group_name, 'group_points', e.group_points,
            'team_no', e.team_no, 'partner_uid', e.partner_uid, 'partner_name', pr.name
          ) order by coalesce(e.rank, 9999), coalesce(e.team_no, 9999), e.score desc, e.wins desc, e.joined_at asc)
          from (
            select * from public.tournament_entries e2 where e2.tournament_id = t.id
            order by coalesce(e2.rank, 9999), coalesce(e2.team_no, 9999), e2.score desc, e2.wins desc, e2.joined_at asc limit 64
          ) e
          join public.profiles p on p.id = e.user_id
          left join public.profiles pr on pr.id = e.partner_uid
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

grant execute on function public.send_tourney_team_invite(uuid, uuid) to authenticated;
grant execute on function public.respond_tourney_team_invite(uuid, boolean) to authenticated;
grant execute on function public.cancel_tourney_team_invite(uuid) to authenticated;
grant execute on function public.my_tourney_team_invites() to authenticated;
