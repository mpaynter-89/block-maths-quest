import { Router } from 'express';

// Usernames are lowercase letters, digits, - and _, 1 to 20 long. No passwords.
export const USERNAME = /^[a-z0-9_-]{1,20}$/;
export const normalise = (u) => String(u ?? '').trim().toLowerCase();

export function playersRouter(db) {
  const r = Router();

  r.use((_req, res, next) => (db ? next() : res.status(503).json({ error: 'no database' })));

  r.param('username', (req, res, next, raw) => {
    const u = normalise(raw);
    if (!USERNAME.test(u)) return res.status(400).json({ error: 'username must be 1-20 letters, numbers, - or _' });
    req.username = u;
    next();
  });

  // Who's played on this server, most recent first (for the "Who's playing?" screen)
  r.get('/', async (_req, res, next) => {
    try {
      const { rows } = await db.query(
        `select username, state->>'name' as name, coalesce((state->>'xp')::int, 0) as xp, updated_at
           from players order by updated_at desc limit 50`);
      res.json(rows);
    } catch (e) { next(e); }
  });

  r.get('/:username', async (req, res, next) => {
    try {
      const { rows } = await db.query(
        'select username, state, updated_at from players where username = $1', [req.username]);
      if (!rows.length) return res.status(404).json({ error: 'not found' });
      res.json(rows[0]);
    } catch (e) { next(e); }
  });

  // Create or overwrite the player's save
  r.put('/:username', async (req, res, next) => {
    const state = req.body?.state;
    if (!state || typeof state !== 'object' || Array.isArray(state)) {
      return res.status(400).json({ error: 'body must be {"state": {...}}' });
    }
    try {
      const { rows } = await db.query(
        `insert into players (username, state) values ($1, $2)
         on conflict (username) do update set state = excluded.state, updated_at = now()
         returning username, updated_at`, [req.username, state]);
      res.json(rows[0]);
    } catch (e) { next(e); }
  });

  return r;
}
