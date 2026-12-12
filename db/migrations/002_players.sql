-- One row per player. No passwords: the username is just a label kids pick.
-- state is the game's whole save object (inventory, scores, base, settings).
create table if not exists players (
  username   text primary key check (username ~ '^[a-z0-9_-]{1,20}$'),
  state      jsonb not null default '{}'::jsonb check (jsonb_typeof(state) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
