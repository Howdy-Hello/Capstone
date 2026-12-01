-- Fair ranked runs (2026-12-01). Builds on 202611300001_single_infinite_run.
--
-- 1. Only the first 30-Day Challenge a player starts in any 24 hours is ranked.
--    The other four daily starts are practice, so abandoning bad markets and
--    finishing only good ones no longer climbs the 30-Day leaderboard.
-- 2. restart_infinite_run(): a player whose one Infinite run became unranked
--    (by loading an older save) can start a fresh, ranked Infinite run, at most
--    once every 7 days. A ranked run can never be restarted, so the reset
--    exploit stays closed. The old run is kept, not deleted; the leaderboard
--    already follows each player's newest Infinite run.
begin;

create or replace function public.start_new_game_with_mode(
  target_game_mode text default 'infinite'
)
returns public.game_sessions
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_session public.game_sessions%rowtype;
  selected_mode text;
  runs_today integer;
  run_cap integer;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  selected_mode := coalesce(nullif(target_game_mode, ''), 'infinite');

  if selected_mode not in ('infinite', 'limited_30') then
    raise exception 'Invalid game mode';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('start_new_game:' || auth.uid()::text, 0));

  if selected_mode = 'infinite' then
    select * into new_session
    from public.game_sessions
    where user_id = auth.uid() and game_mode = 'infinite'
    order by started_at desc, id desc
    limit 1
    for update;

    if found then
      update public.game_sessions
      set status = 'paused', updated_at = now()
      where user_id = auth.uid() and status = 'active' and id <> new_session.id;

      update public.game_sessions
      set status = 'active', updated_at = now()
      where id = new_session.id
      returning * into new_session;

      return new_session;
    end if;
  end if;

  run_cap := 5;
  select count(*) into runs_today
  from public.game_sessions
  where user_id = auth.uid()
    and coalesce(started_mode, game_mode) = selected_mode
    and started_at > now() - interval '24 hours';

  if runs_today >= run_cap and exists (
    select 1 from public.game_sessions where user_id = auth.uid() and status = 'active'
  ) then
    raise exception 'You can start % % runs per day. Try again tomorrow.',
      run_cap, '30-day';
  end if;

  update public.game_sessions
  set status = 'paused', updated_at = now()
  where user_id = auth.uid()
    and status = 'active';

  insert into public.game_sessions (
    user_id, status, game_mode, started_mode, game_seed, current_day,
    starting_cash, cash_balance, portfolio_value, net_worth, ranked
  )
  values (
    auth.uid(), 'active', selected_mode, selected_mode, public.random_market_seed(), 1,
    2000, 2000, 0, 2000,
    -- First Infinite run is always ranked; a challenge only if it is today's first.
    selected_mode = 'infinite' or runs_today = 0
  )
  returning * into new_session;

  return new_session;
end;
$$;

revoke all on function public.start_new_game_with_mode(text) from public, anon;
grant execute on function public.start_new_game_with_mode(text) to authenticated;

create or replace function public.restart_infinite_run()
returns public.game_sessions
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_run public.game_sessions%rowtype;
  new_session public.game_sessions%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('start_new_game:' || auth.uid()::text, 0));

  select * into current_run
  from public.game_sessions
  where user_id = auth.uid() and game_mode = 'infinite'
  order by started_at desc, id desc
  limit 1
  for update;

  if not found then
    raise exception 'You have no Infinite run to restart.';
  end if;

  if current_run.ranked then
    raise exception 'Your Infinite run is still ranked, so it can''t be restarted.';
  end if;

  if exists (
    select 1 from public.game_sessions
    where user_id = auth.uid()
      and coalesce(started_mode, game_mode) = 'infinite'
      and started_at > now() - interval '7 days'
  ) then
    raise exception 'You can restart your Infinite run once every 7 days.';
  end if;

  update public.game_sessions
  set status = 'paused', updated_at = now()
  where user_id = auth.uid() and status = 'active';

  insert into public.game_sessions (
    user_id, status, game_mode, started_mode, game_seed, current_day,
    starting_cash, cash_balance, portfolio_value, net_worth, ranked
  )
  values (
    auth.uid(), 'active', 'infinite', 'infinite', public.random_market_seed(), 1,
    2000, 2000, 0, 2000, true
  )
  returning * into new_session;

  return new_session;
end;
$$;

revoke all on function public.restart_infinite_run() from public, anon;
grant execute on function public.restart_infinite_run() to authenticated;

commit;
