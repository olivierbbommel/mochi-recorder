-- Keys that come with the account, so signing in is all a new Mac needs: the Claude API key for
-- summaries. Row level security is on with no policies, so the publishable key and signed-in
-- clients can never read this table directly; only mochi-api (service role) reads or writes it,
-- and only for the owner's account.
create table if not exists public.account_keys (
  name text primary key check (name in ('ANTHROPIC_API_KEY')),
  value text not null,
  updated_at timestamptz not null default now()
);
alter table public.account_keys enable row level security;
revoke all on public.account_keys from anon, authenticated;
-- New public tables are no longer exposed to the Data API by default (Supabase, Oct 30 2026),
-- so mochi-api's service role needs an explicit grant.
grant select, insert, update, delete on public.account_keys to service_role;
