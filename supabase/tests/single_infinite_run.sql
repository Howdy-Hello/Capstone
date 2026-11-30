-- Run as the database owner after migrations; all test data is rolled back.
begin;

do $$
declare
  player uuid := gen_random_uuid();
  other_player uuid := gen_random_uuid();
  endless public.game_sessions%rowtype;
  challenge public.game_sessions%rowtype;
  resumed public.game_sessions%rowtype;
  slot uuid;
  stock bigint;
  original_seed text;
begin
  insert into auth.users (id) values (player), (other_player);
  perform set_config('request.jwt.claim.sub', player::text, true);
  select id into strict stock from public.stocks order by id limit 1;

  endless := public.start_new_game_with_mode('infinite');
  original_seed := endless.game_seed;
  update public.game_sessions
  set current_day = 42, cash_balance = 1234, unpaid_bills = 50,
      market_phase = 'after_hours', advisor_ids = array['riley']
  where id = endless.id;
  insert into public.holdings (session_id, stock_id, quantity, average_purchase_price)
  values (endless.id, stock, 3, 95);

  resumed := public.start_new_game_with_mode('infinite');
  assert resumed.id = endless.id, 'Repeated Infinite starts must reuse the session';
  assert resumed.game_seed = original_seed and resumed.current_day = 42;
  assert resumed.cash_balance = 1234 and resumed.unpaid_bills = 50;
  assert resumed.market_phase = 'after_hours' and resumed.advisor_ids = array['riley'];
  assert (select quantity = 3 from public.holdings where session_id = endless.id and stock_id = stock);
  assert (select count(*) = 1 from public.game_sessions where user_id = player);

  challenge := public.start_new_game_with_mode('limited_30');
  assert challenge.id <> endless.id and challenge.current_day = 1;
  assert (select status = 'paused' from public.game_sessions where id = endless.id);
  resumed := public.start_new_game_with_mode('infinite');
  assert resumed.id = endless.id and resumed.current_day = 42 and resumed.cash_balance = 1234;
  assert (select status = 'paused' from public.game_sessions where id = challenge.id);

  -- A challenge save loaded from Infinite must not turn Infinite into a challenge.
  insert into public.save_slots (user_id, game_day, game_mode, game_seed, cash_balance, net_worth)
  values (player, 3, 'limited_30', challenge.game_seed, 1500, 1500) returning id into slot;
  resumed := public.restore_save_slot(slot);
  assert resumed.game_mode = 'limited_30' and resumed.id <> endless.id and resumed.current_day = 3;
  challenge := public.restore_save_slot(slot);
  assert challenge.id = resumed.id, 'Loading again must reuse the active challenge';
  assert (select count(*) = 2 from public.game_sessions where user_id = player and started_mode = 'limited_30');
  resumed := public.start_new_game_with_mode('infinite');
  assert resumed.id = endless.id and resumed.game_seed = original_seed and resumed.current_day = 42;
  assert resumed.cash_balance = 1234 and resumed.market_phase = 'after_hours';
  assert (select quantity = 3 from public.holdings where session_id = endless.id and stock_id = stock);

  -- A matching Infinite save loaded from a challenge restores the same Infinite session.
  challenge := public.start_new_game_with_mode('limited_30');
  insert into public.save_slots (user_id, game_day, game_mode, game_seed, cash_balance, net_worth)
  values (player, 40, 'infinite', original_seed, 1800, 1800) returning id into slot;
  resumed := public.restore_save_slot(slot);
  assert resumed.id = endless.id and resumed.game_mode = 'infinite' and resumed.current_day = 40;
  assert (select game_mode = 'limited_30' and status = 'paused' from public.game_sessions where id = challenge.id);
  assert (select count(*) = 1 from public.game_sessions where user_id = player and game_mode = 'infinite');

  update public.save_slots set game_seed = 'OTHERSEED' where id = slot;
  begin
    perform public.restore_save_slot(slot);
    raise exception 'A different Infinite seed was accepted';
  exception when raise_exception then
    if sqlerrm not like 'This save belongs to a different Infinite run.%' then raise; end if;
  end;
  resumed := public.start_new_game_with_mode('infinite');
  assert resumed.id = endless.id and resumed.game_seed = original_seed;

  -- Preserve old duplicate records but always return the newest Infinite run.
  insert into public.game_sessions (user_id, game_mode, started_mode, game_seed, status, started_at, updated_at)
  values (player, 'infinite', 'infinite', 'LEGACYSEED', 'paused', now() - interval '2 days', now() - interval '2 days');
  resumed := public.start_new_game_with_mode('infinite');
  assert resumed.id = endless.id;
  assert (select count(*) = 2 from public.game_sessions where user_id = player and game_mode = 'infinite');

  -- Resuming remains available after the unchanged five-challenge daily cap.
  perform public.start_new_game_with_mode('limited_30');
  perform public.start_new_game_with_mode('limited_30');
  begin
    perform public.start_new_game_with_mode('limited_30');
    raise exception 'Daily challenge cap was bypassed';
  exception when raise_exception then
    if sqlerrm not like 'You can start 5 30-day runs per day.%' then raise; end if;
  end;
  resumed := public.start_new_game_with_mode('infinite');
  assert resumed.id = endless.id;
  assert (select count(*) = 1 from public.game_sessions where user_id = player and status = 'active');

  perform set_config('request.jwt.claim.sub', other_player::text, true);
  resumed := public.start_new_game_with_mode('infinite');
  assert resumed.user_id = other_player and resumed.id <> endless.id;
  begin
    perform public.restore_save_slot(slot);
    raise exception 'Another player''s save was accepted';
  exception when raise_exception then
    if sqlerrm <> 'Save slot not found' then raise; end if;
  end;

  perform set_config('request.jwt.claim.sub', '', true);
  begin
    perform public.start_new_game_with_mode('infinite');
    raise exception 'Unauthenticated start was accepted';
  exception when raise_exception then
    if sqlerrm <> 'Authentication required' then raise; end if;
  end;
end;
$$;

rollback;
