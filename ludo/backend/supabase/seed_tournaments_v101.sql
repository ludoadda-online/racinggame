-- Ludo Adda v101: Seed 4 attractive live & upcoming tournaments
-- Safe to run multiple times (skips if a tournament with the same title already exists).
-- Run once in Supabase Dashboard -> SQL Editor.

insert into public.tournaments (title, mode, entry_fee, prize_pool, prize_split, max_players, starts_at, ends_at, status)
select v.title, v.mode, v.entry_fee, v.prize_pool, v.prize_split::jsonb, v.max_players, v.starts_at, v.ends_at, v.status
from (values
  ('🔥 সাপ্তাহিক মেগা কাপ',          'any', 100, 5000,  '[50,30,20]', 64, now() - interval '1 hour',  now() + interval '3 days',  'live'),
  ('⚡ কুইক ফ্রি ব্লিটজ',             'any',   0,  500,  '[50,30,20]', 32, now() - interval '30 min',  now() + interval '12 hours','live'),
  ('👑 শুক্রবারের চ্যাম্পিয়নস লিগ',  '4p',   50, 2500,  '[50,30,20]', 64, now() + interval '2 hours', now() + interval '4 days',  'open'),
  ('💎 ১v১ ডুয়েল মাস্টার্স',          '1v1', 200, 10000, '[50,30,20]', 32, now() + interval '1 hour',  now() + interval '5 days',  'open')
) as v(title, mode, entry_fee, prize_pool, prize_split, max_players, starts_at, ends_at, status)
where not exists (
  select 1 from public.tournaments t where t.title = v.title
);
