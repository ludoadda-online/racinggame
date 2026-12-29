// ai-tourney-plan: Ultra low-token AI Tournament Planner for Ludo Adda Admin Panel
// Uses Gemini 2.5 Flash-Lite with strict JSON output (~120 prompt tokens, <=300 output tokens).
// Only accounts in public.admins may call this.
// Stands alone so it can be pasted straight into Supabase Dashboard -> Edge Functions -> ai-tourney-plan.
//
// Secret (Supabase -> Edge Functions -> Secrets):
//   GEMINI_API_KEY   (free/cheap key from Google AI Studio)
//
// Body: { prompt: string, tz_offset_min?: number }
// Response: { ok: true, plan: {...}, usage?: {...} } | { ok: false, reason: 'no_key' | ... }
import { createClient } from 'npm:@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

const SYS_PROMPT = `You configure Ludo Adda tournaments. Return ONLY valid JSON matching:
{"title":string(max 60,Bangla/English),"format":"leaderboard"|"knockout"|"worldcup","mode":"1v1"|"2v2"|"3p"|"4p"|"any","variant":"classic"|"quick","win_rule":"classic"|"kill1"|"home1","bracket_size":int(4..64),"max_players":int(4..200),"min_players":int(2..16),"group_count":int(0|2|4|8),"advance_per_group":int(1|2),"entry_fee":int(0..10000),"prize_pool":int(0..1000000),"prize_split":[int,int,int],"round_minutes":int(0=unlimited),"checkin_minutes":int(3..15),"third_place":bool,"starts_in_minutes":int(10..10080),"duration_hours":int(1..168),"summary_bn":string(1 short Bangla sentence)}
Rules: World Cup -> format="worldcup", group_count=2 (<=8p) or 4 (9..24p) or 8 (32+p), advance_per_group=2. Teams -> mode="2v2". Fast/Quick -> variant="quick". 1-kill -> win_rule="kill1". 1-home -> win_rule="home1". Default round_minutes=0 (play until win/lose).`;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ ok: false, reason: 'method' }, 405);

  try {
    const sbUrl = Deno.env.get('SUPABASE_URL') || '';
    const sbKey = Deno.env.get('SUPABASE_ANON_KEY') || '';
    const auth = req.headers.get('Authorization') || '';
    if (!auth) return json({ ok: false, reason: 'unauth' }, 401);

    const sb = createClient(sbUrl, sbKey, { global: { headers: { Authorization: auth } } });
    const { data: uData, error: uErr } = await sb.auth.getUser();
    if (uErr || !uData?.user) return json({ ok: false, reason: 'unauth' }, 401);

    const { data: adm } = await sb.from('admins').select('user_id').eq('user_id', uData.user.id).maybeSingle();
    if (!adm) return json({ ok: false, reason: 'forbidden' }, 403);

    const apiKey = Deno.env.get('GEMINI_API_KEY') || '';
    if (!apiKey) return json({ ok: false, reason: 'no_key' }, 200);

    const body = await req.json().catch(() => ({}));
    const prompt = String(body?.prompt || '').trim().slice(0, 400);
    if (!prompt) return json({ ok: false, reason: 'empty_prompt' }, 400);

    const bdNow = new Date(Date.now() + 6 * 3600_000).toISOString().slice(0, 16).replace('T', ' ') + ' BST';
    const url = `https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-lite:generateContent?key=${encodeURIComponent(apiKey)}`;
    const r = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: SYS_PROMPT }] },
        contents: [{ role: 'user', parts: [{ text: `Now: ${bdNow}\nRequest: ${prompt}` }] }],
        generationConfig: {
          temperature: 0.2,
          maxOutputTokens: 300,
          responseMimeType: 'application/json',
        },
      }),
    });

    const d = await r.json().catch(() => ({}));
    if (!r.ok) return json({ ok: false, reason: d?.error?.message || `gemini_${r.status}` }, 200);

    const raw = d?.candidates?.[0]?.content?.parts?.[0]?.text || '';
    const plan = JSON.parse(raw);
    return json({ ok: true, plan, usage: d?.usageMetadata || null });
  } catch (e) {
    return json({ ok: false, reason: String(e?.message || e) }, 200);
  }
});
