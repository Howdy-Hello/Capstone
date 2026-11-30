-- One continuing Infinite run per player. New 30-Day Challenges stay separate.
-- Legacy duplicate runs remain stored; the newest one is the continuing run.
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

  -- Serialises concurrent starts by the same player so the cap holds.
  perform pg_advisory_xact_lock(hashtextextended('start_new_game:' || auth.uid()::text, 0));

  -- Keep the newest legacy Infinite run; older runs and saves are not deleted.
  -- Resuming happens before the daily cap and preserves all gameplay state.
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
    user_id,
    status,
    game_mode,
    started_mode,
    game_seed,
    current_day,
    starting_cash,
    cash_balance,
    portfolio_value,
    net_worth
  )
  values (
    auth.uid(),
    'active',
    selected_mode,
    selected_mode,
    public.random_market_seed(),
    1,
    2000,
    2000,
    0,
    2000
  )
  returning * into new_session;

  return new_session;
end;
$$;

revoke all on function public.start_new_game_with_mode(text) from public, anon;
grant execute on function public.start_new_game_with_mode(text) to authenticated;

-- Restore into the matching mode so a challenge save cannot overwrite the
-- player's Infinite session, and an old Infinite seed cannot replace it.
create or replace function public.restore_save_slot(
  p_slot_id uuid
)
returns public.game_sessions
language plpgsql
security definer
set search_path = ''
as $$
declare
  slot_row    public.save_slots%rowtype;
  session_row public.game_sessions%rowtype;
  h           jsonb;
  stock_id_   bigint;
  seen_day    integer;
  keeps_rank  boolean;
  regenerate  boolean;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  select * into slot_row
  from   public.save_slots
  where  id = p_slot_id and user_id = auth.uid();

  if not found then
    raise exception 'Save slot not found';
  end if;

  -- Share the start lock: a restore must not change another run's mode.
  perform pg_advisory_xact_lock(hashtextextended('start_new_game:' || auth.uid()::text, 0));

  if slot_row.game_mode = 'infinite' then
    select * into session_row
    from public.game_sessions
    where user_id = auth.uid() and game_mode = 'infinite'
    order by started_at desc, id desc
    limit 1
    for update;

    if not found or session_row.game_seed is distinct from slot_row.game_seed then
      raise exception 'This save belongs to a different Infinite run. You can only load saves from your current Infinite run.';
    end if;
  else
    select * into session_row
    from public.game_sessions
    where user_id = auth.uid() and status = 'active' and game_mode = 'limited_30'
    order by updated_at desc
    limit 1
    for update;

    if not found then
      session_row := public.start_new_game_with_mode('limited_30');
    end if;
  end if;

  update public.game_sessions
  set status = 'paused', updated_at = now()
  where user_id = auth.uid() and status = 'active' and id <> session_row.id;

  update public.game_sessions set status = 'active' where id = session_row.id;

  select max_day into seen_day
  from public.market_seed_progress
  where user_id = auth.uid()
    and game_mode = slot_row.game_mode
    and game_seed = slot_row.game_seed;

  -- The player has already seen this market past the slot's day (202610060002).
  keeps_rank := slot_row.ranked and slot_row.game_day >= coalesce(seen_day, 0);

  -- BUG-034: an engine-1 endless market replays the public script.
  if slot_row.market_engine < 2 and slot_row.game_mode = 'infinite' then
    keeps_rank := false;
  end if;

  -- Stored market rows belong to one mode + seed + engine. Same fingerprint:
  -- they are exactly what the generator would produce again, and rows past
  -- the restored day stay hidden by RLS. Otherwise the server regenerates --
  -- from the secret seed, so a legacy plain seed is never reused (BUG-006).
  regenerate := session_row.market_fingerprint is distinct from
    public.market_fingerprint_for(slot_row.game_mode, slot_row.game_seed, slot_row.market_engine);
  if regenerate then
    delete from public.session_stock_prices where session_id = session_row.id;
    delete from public.session_market_news where session_id = session_row.id;
    update public.game_sessions
    set market_generated_through = 0,
        market_fingerprint = null,
        market_seed_secret = true
    where id = session_row.id;
  end if;

  update public.game_sessions
  set    cash_balance    = slot_row.cash_balance,
         unpaid_bills    = slot_row.unpaid_bills,
         current_day     = slot_row.game_day,
         game_mode       = slot_row.game_mode,
         game_seed       = slot_row.game_seed,
         market_engine   = slot_row.market_engine,
         ranked          = keeps_rank,
         net_worth       = slot_row.net_worth,
         -- net_worth = cash + holdings - debt, floored at 0, so add the debt
         -- back; recompute_session_value below sets the exact value.
         portfolio_value = greatest(0, slot_row.net_worth - slot_row.cash_balance + slot_row.unpaid_bills),
         -- Rebase the bill clock onto the restored day (202608270001).
         bills_paid_through_day = greatest(0, floor(slot_row.game_day / 7.0)::integer * 7),
         -- BUG-036: a restored run starts fresh streaks; otherwise the
         -- streaks of the abandoned timeline carried into the loaded one.
         cash_discipline_streak = 0,
         hot_streak_days        = 0,
         streak_prev_net_worth  = slot_row.net_worth,
         streak_last_day        = slot_row.game_day,
         market_phase    = 'market_open',
         advisor_ids     = slot_row.advisor_ids,
         updated_at      = now()
  where  id = session_row.id;

  delete from public.holdings where session_id = session_row.id;

  for h in select * from jsonb_array_elements(slot_row.holdings_snapshot)
  loop
    select id into stock_id_ from public.stocks where symbol = (h->>'symbol');
    if found and (h->>'shares')::integer > 0 then
      insert into public.holdings(session_id, stock_id, quantity, average_purchase_price)
      values (
        session_row.id,
        stock_id_,
        (h->>'shares')::integer,
        (h->>'averageCost')::numeric
      );
    end if;
  end loop;

  perform public.recompute_session_value(session_row.id);

  select * into session_row from public.game_sessions where id = session_row.id;

  delete from public.account_flows where session_id = session_row.id;
  insert into public.account_flows (session_id, game_day, kind, amount)
  values (session_row.id, session_row.current_day, 'opening', session_row.net_worth);

  return session_row;
end;
$$;

revoke all on function public.restore_save_slot(uuid) from public, anon;
grant execute on function public.restore_save_slot(uuid) to authenticated;

commit;
