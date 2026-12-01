-- Run as the database owner after migrations; all test data is rolled back.
begin;

do $$
declare
  player uuid := gen_random_uuid();
  endless public.game_sessions%rowtype;
  run public.game_sessions%rowtype;
  fresh public.game_sessions%rowtype;
begin
  insert into auth.users (id) values (player);
  perform set_config('request.jwt.claim.sub', player::text, true);

  -- Only the first 30-Day Challenge in 24 hours is ranked.
  run := public.start_new_game_with_mode('limited_30');
  assert run.ranked, 'First challenge of the day must be ranked';
  run := public.start_new_game_with_mode('limited_30');
  assert not run.ranked, 'Second challenge of the day must be practice';

  -- A ranked Infinite run cannot be restarted.
  endless := public.start_new_game_with_mode('infinite');
  assert endless.ranked;
  begin
    perform public.restart_infinite_run();
    raise exception 'A ranked Infinite run was restarted';
  exception when raise_exception then
    if sqlerrm not like 'Your Infinite run is still ranked%' then raise; end if;
  end;

  -- Unranked and started within 7 days: still locked.
  update public.game_sessions set ranked = false where id = endless.id;
  begin
    perform public.restart_infinite_run();
    raise exception 'The 7-day restart limit was bypassed';
  exception when raise_exception then
    if sqlerrm not like 'You can restart your Infinite run once every 7 days.%' then raise; end if;
  end;

  -- Unranked and older than 7 days: a fresh ranked run, old run kept.
  update public.game_sessions set started_at = now() - interval '8 days' where id = endless.id;
  fresh := public.restart_infinite_run();
  assert fresh.id <> endless.id and fresh.ranked and fresh.current_day = 1 and fresh.cash_balance = 2000;
  assert (select status = 'paused' from public.game_sessions where id = endless.id);
  assert (select count(*) = 1 from public.game_sessions where user_id = player and status = 'active');

  -- Continue Infinite now returns the fresh run, and it is on the leaderboard.
  run := public.start_new_game_with_mode('infinite');
  assert run.id = fresh.id;
  assert exists (select 1 from public.get_leaderboard(100) where user_id = player);
end;
$$;

rollback;
