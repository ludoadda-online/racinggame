import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(HERE, '..', '..', '..');
const CONFIG_FILE = path.join(REPO_ROOT, 'ludo', 'src', 'config.js');

function getProjectRef() {
  if (process.env.SUPABASE_PROJECT_REF) return process.env.SUPABASE_PROJECT_REF.trim();
  const cfg = fs.readFileSync(CONFIG_FILE, 'utf8');
  const m = cfg.match(/SUPABASE_URL:\s*['"]https:\/\/([a-z0-9-]+)\.supabase\.co['"]/i);
  if (!m) throw new Error('Could not parse SUPABASE_URL project ref from ludo/src/config.js');
  return m[1];
}

function sqlLit(val) {
  return `'${String(val ?? '').replace(/'/g, "''")}'`;
}

async function execSql(projectRef, token, query) {
  const res = await fetch(`https://api.supabase.com/v1/projects/${projectRef}/database/query`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ query }),
  });
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : []; } catch {}
  if (!res.ok) {
    const msg = (json && (json.message || json.error || json.msg)) || text || `HTTP ${res.status}`;
    throw new Error(`Supabase Management API (${res.status}): ${msg}`);
  }
  return Array.isArray(json) ? json : (json ? [json] : []);
}

function discoverMigrations() {
  return fs.readdirSync(HERE)
    .map(name => {
      const m = name.match(/^migration_v(\d+)_.*\.sql$/i);
      if (!m) return null;
      const fullPath = path.join(HERE, name);
      const sql = fs.readFileSync(fullPath, 'utf8');
      const sha256 = crypto.createHash('sha256').update(sql).digest('hex');
      return { version: Number(m[1]), filename: name, fullPath, sql, sha256 };
    })
    .filter(Boolean)
    .sort((a, b) => a.version - b.version);
}

async function ensureTrackingTable(projectRef, token) {
  await execSql(projectRef, token, `
    create table if not exists public._db_migrations (
      version int primary key,
      filename text not null,
      sha256 text not null,
      applied_at timestamptz not null default now(),
      note text
    );
    alter table public._db_migrations enable row level security;
  `);
}

async function recordMigration(projectRef, token, m, note) {
  await execSql(projectRef, token, `
    insert into public._db_migrations (version, filename, sha256, note)
    values (${m.version}, ${sqlLit(m.filename)}, ${sqlLit(m.sha256)}, ${sqlLit(note)})
    on conflict (version) do update set
      filename = excluded.filename,
      sha256 = excluded.sha256,
      applied_at = now(),
      note = excluded.note;
  `);
}

async function main() {
  const token = (process.env.SUPABASE_ACCESS_TOKEN || '').trim();
  if (!token) throw new Error('SUPABASE_ACCESS_TOKEN environment variable is required.');

  const projectRef = getProjectRef();
  const customSql = (process.env.CUSTOM_SQL || '').trim();
  const singleFile = (process.env.MIGRATION_FILE || '').trim();
  const baselineUpTo = Math.max(0, Number(process.env.BASELINE_UP_TO || 0));

  if (customSql) {
    console.log(`Running custom SQL via Supabase Management API on project ${projectRef}...`);
    const rows = await execSql(projectRef, token, customSql);
    console.log(`Success. Returned ${rows.length} row(s):`);
    console.log(JSON.stringify(rows.slice(0, 50), null, 2));
    return;
  }

  await ensureTrackingTable(projectRef, token);
  const allMigrations = discoverMigrations();

  if (singleFile) {
    const absTarget = path.resolve(REPO_ROOT, singleFile);
    const relFromHere = path.relative(HERE, absTarget);
    if (relFromHere.startsWith('..') || path.isAbsolute(relFromHere) || !fs.existsSync(absTarget)) {
      throw new Error(`Invalid migration file path inside ludo/backend/supabase: ${singleFile}`);
    }
    const name = path.basename(absTarget);
    const vm = name.match(/^migration_v(\d+)_.*\.sql$/i);
    const sql = fs.readFileSync(absTarget, 'utf8');
    const sha256 = crypto.createHash('sha256').update(sql).digest('hex');
    console.log(`Applying requested file: ${name} ...`);
    await execSql(projectRef, token, sql);
    if (vm) {
      await recordMigration(projectRef, token, { version: Number(vm[1]), filename: name, sha256 }, 'manual_dispatch');
    }
    console.log(`Applied ${name} cleanly.`);
    return;
  }

  const applied = await execSql(projectRef, token, 'select version, filename, sha256, applied_at from public._db_migrations order by version asc;');
  const appliedMap = new Map(applied.map(r => [Number(r.version), r]));

  if (applied.length === 0 && baselineUpTo > 0) {
    const toBaseline = allMigrations.filter(m => m.version <= baselineUpTo);
    console.log(`Initial _db_migrations bootstrap: recording ${toBaseline.length} already-applied migration(s) up to v${baselineUpTo}...`);
    for (const m of toBaseline) {
      await recordMigration(projectRef, token, m, 'baseline_already_applied');
      appliedMap.set(m.version, { version: m.version, filename: m.filename, sha256: m.sha256 });
    }
  }

  const pending = allMigrations.filter(m => !appliedMap.has(m.version));
  if (pending.length === 0) {
    console.log(`Database is up to date (${appliedMap.size} migration(s) tracked through v${allMigrations.at(-1)?.version || 0}).`);
  } else {
    for (const m of pending) {
      console.log(`Applying v${m.version} (${m.filename})...`);
      await execSql(projectRef, token, m.sql);
      await recordMigration(projectRef, token, m, 'api_migration');
      console.log(`Applied v${m.version} (${m.filename}) successfully.`);
    }
  }

  const finalRows = await execSql(projectRef, token, 'select version, filename, note, applied_at from public._db_migrations order by version desc limit 10;');
  console.log('Latest tracked migrations:', JSON.stringify(finalRows, null, 2));
}

main().catch(err => {
  console.error(err && err.stack ? err.stack : String(err));
  process.exit(1);
});
