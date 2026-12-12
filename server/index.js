import express from 'express';
import pg from 'pg';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { playersRouter } from './players.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT || 3000);

// Database is optional for now: the game still saves progress in the browser.
// Set DATABASE_URL (compose does this) and the pool is ready for new API routes.
export const db = process.env.DATABASE_URL
  ? new pg.Pool({ connectionString: process.env.DATABASE_URL, connectionTimeoutMillis: 3000 })
  : null;
// Without this, a Postgres restart kills the app via an unhandled 'error' event.
db?.on('error', (err) => console.error('postgres pool error:', err.message));

const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '256kb' }));

app.get('/api/health', async (_req, res) => {
  const out = { ok: true, db: 'not configured' };
  if (db) {
    try {
      await db.query('select 1');
      out.db = 'up';
    } catch (err) {
      out.ok = false;
      out.db = 'down';
    }
  }
  res.status(out.ok ? 200 : 503).json(out);
});

app.use('/api/players', playersRouter(db));
// Add more API routes here

app.use('/api', (_req, res) => res.status(404).json({ error: 'not found' }));
app.use('/api', (err, _req, res, _next) => {
  console.error(err);
  res.status(err.status || 500).json({ error: err.status ? err.message : 'server error' });
});

app.use(express.static(path.join(__dirname, '..', 'public'), { extensions: ['html'] }));

const server = app.listen(PORT, () => console.log(`Block Maths Quest on :${PORT}`));

const shutdown = () => server.close(() => (db ? db.end() : Promise.resolve()).then(() => process.exit(0)));
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);
