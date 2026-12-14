-- Stage 1 hotfix (2026-12-14): stop signed-in users and anonymous visitors changing their own
-- account record (admin flags, plan, Stripe ids, suspension, trial dates) or their AI usage count,
-- and stop them calling the server-only AI allowance / clean-up functions directly.
--
-- Live state before this script is recorded in the local backup (db-checks-2026-12-14.txt):
--   profiles  "own profile"  ALL  to public  using (auth.uid() = user_id)
--   usage     "own usage"    ALL  to public  using (auth.uid() = user_id)
--   consume_ai_usage / refund_ai_usage / cleanup_old_* executable by anon and authenticated
--   authenticated holds every table privilege on profiles and usage
--
-- Every write to profiles and usage in the app goes through the server (service role) or a
-- SECURITY DEFINER function, except one: the first-time profile insert in
-- src/lib/billing/entitlements.ts createDefaultProfile(), a fallback for accounts that predate the
-- sign-up trigger. That insert stays allowed, but a trigger forces every protected field on it back
-- to the normal new-user values.
--
-- Runs as one transaction: if the safety check at the top fails, nothing is changed.
-- Undo script: see the bottom of this file.

begin;

-- 0. Safety check: refuse to run if the live profiles table has a column this script does not know
--    about (a field the insert trigger below would not protect).
do $$
declare
  unknown text;
begin
  select string_agg(column_name, ', ' order by column_name)
    into unknown
    from information_schema.columns
   where table_schema = 'public'
     and table_name = 'profiles'
     and column_name not in (
       'id', 'created_at', 'updated_at', 'user_id', 'tier',
       'trial_started_at', 'trial_ends_at',
       'subscription_tier', 'subscription_status', 'subscription_current_period_end',
       'stripe_customer_id', 'stripe_subscription_id',
       'access_blocked_at', 'access_block_reason',
       'is_admin', 'is_platform_admin', 'is_developer'
     );
  if unknown is not null then
    raise exception 'STOPPED - nothing was changed. profiles has columns this fix does not cover: %. Send this message to Claude.', unknown;
  end if;
end;
$$;

-- 1. profiles: owners may read and create their own row; they may no longer change or delete it.
drop policy if exists "own profile" on public.profiles;
drop policy if exists "users_insert_own_profile" on public.profiles;
create policy "users_insert_own_profile"
  on public.profiles
  for insert
  to authenticated
  with check (auth.uid() = user_id);
-- ("users_read_own_profile" SELECT policy is kept as is.)

revoke update, delete, truncate, references, trigger on public.profiles from anon, authenticated;
revoke insert on public.profiles from anon;

-- 2. profiles: any row a user creates gets normal new-user values in every protected field.
--    Server code (service_role) and database-internal jobs (e.g. the sign-up trigger, which runs as
--    its owner) are not affected.
create or replace function public.protect_profile_fields()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;

  if tg_op = 'INSERT' then
    new.tier := 'free_trial';
    new.trial_started_at := now();
    new.trial_ends_at := now() + interval '30 days';
    new.subscription_tier := 'free_trial';
    new.subscription_status := 'trialing';
    new.subscription_current_period_end := null;
    new.stripe_customer_id := null;
    new.stripe_subscription_id := null;
    new.access_blocked_at := null;
    new.access_block_reason := null;
    new.is_admin := false;
    new.is_platform_admin := false;
    new.is_developer := false;
    return new;
  end if;

  raise exception 'Account records can only be changed by the server' using errcode = '42501';
end;
$$;

drop trigger if exists protect_profile_fields on public.profiles;
create trigger protect_profile_fields
  before insert or update on public.profiles
  for each row execute function public.protect_profile_fields();

-- 3. usage: owners may read their own count; only the server and the AI allowance functions write it.
drop policy if exists "own usage" on public.usage;
-- ("users_read_own_usage" SELECT policy is kept as is.)
revoke insert, update, delete, truncate, references, trigger on public.usage from anon, authenticated;

-- 4. Server-only functions: remove the run access Supabase grants to anon and authenticated.
--    The app calls these only through the server account (src/lib/supabase/usage.ts) and pg_cron.
revoke execute on function public.consume_ai_usage from public, anon, authenticated;
revoke execute on function public.refund_ai_usage from public, anon, authenticated;
revoke execute on function public.cleanup_old_import_event_traces from public, anon, authenticated;
revoke execute on function public.cleanup_old_app_system_events from public, anon, authenticated;
grant execute on function public.consume_ai_usage to service_role;
grant execute on function public.refund_ai_usage to service_role;
grant execute on function public.cleanup_old_import_event_traces to service_role;
grant execute on function public.cleanup_old_app_system_events to service_role;

commit;

-- ---------------------------------------------------------------------------------------------
-- UNDO SCRIPT - puts back exactly the rules recorded on 2026-12-14. Only run if something breaks.
-- ---------------------------------------------------------------------------------------------
-- begin;
-- drop trigger if exists protect_profile_fields on public.profiles;
-- drop function if exists public.protect_profile_fields();
-- drop policy if exists "users_insert_own_profile" on public.profiles;
-- drop policy if exists "own profile" on public.profiles;
-- create policy "own profile" on public.profiles for all to public using (auth.uid() = user_id);
-- drop policy if exists "own usage" on public.usage;
-- create policy "own usage" on public.usage for all to public using (auth.uid() = user_id);
-- grant select, insert, update, delete, truncate, references, trigger on public.profiles, public.usage to anon, authenticated;
-- grant execute on function public.consume_ai_usage to anon, authenticated;
-- grant execute on function public.refund_ai_usage to anon, authenticated;
-- grant execute on function public.cleanup_old_import_event_traces to anon, authenticated;
-- grant execute on function public.cleanup_old_app_system_events to anon, authenticated;
-- commit;
