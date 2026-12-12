-- First migration. Add new files as 002_xxx.sql, 003_xxx.sql ... never edit an applied one.
create table if not exists app_meta (
  key   text primary key,
  value text not null
);
insert into app_meta (key, value) values ('created_at', now()::text) on conflict do nothing;
