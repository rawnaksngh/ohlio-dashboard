-- Channel Universe Agent
-- After every DCR upload the agent reads the outlet master (sheet "Retailer SKU Wise Value"),
-- counts each channel's universe (mapped outlets), its billed coverage MTD / last month / YTD and
-- value, compares that with the targets and market potential entered on channel-universe.html,
-- and writes plain-language insights. Pages read the results anonymously; only admins edit inputs.

-- ---------- inputs (edited by admins) ----------
create table if not exists public.channel_universe (
  channel text primary key,
  potential_outlets integer check (potential_outlets is null or potential_outlets >= 0),
  note text,
  updated_at timestamptz not null default now()
);

create table if not exists public.channel_targets (
  month date not null,                       -- first day of the month
  channel text not null,
  value_lakh numeric check (value_lakh is null or value_lakh >= 0),
  billed_outlets integer check (billed_outlets is null or billed_outlets >= 0),
  updated_at timestamptz not null default now(),
  primary key (month, channel)
);

-- ---------- agent output ----------
create table if not exists public.channel_agent_runs (
  id bigint generated always as identity primary key,
  upload_id uuid references public.uploads(id) on delete set null,
  data_month date not null,
  data_date date not null,
  month_label text not null,
  prev_label text,
  ran_at timestamptz not null default now()
);
create index if not exists channel_agent_runs_upload_idx on public.channel_agent_runs (upload_id);

create table if not exists public.channel_agent_stats (
  run_id bigint not null references public.channel_agent_runs(id) on delete cascade,
  channel text not null,
  region text not null,                      -- 'All' = channel total
  outlets integer not null default 0,
  active integer not null default 0,
  billed_mtd integer not null default 0,
  billed_prev integer not null default 0,
  billed_ytd integer not null default 0,
  lapsed integer not null default 0,         -- billed last month, not this month
  never_billed integer not null default 0,   -- no bill this year
  value_mtd numeric not null default 0,      -- ₹ lakh
  value_prev numeric not null default 0,
  value_ytd numeric not null default 0,
  primary key (run_id, channel, region)
);

create table if not exists public.channel_agent_insights (
  id bigint generated always as identity primary key,
  run_id bigint not null references public.channel_agent_runs(id) on delete cascade,
  channel text not null,                     -- 'All' = across channels
  severity text not null check (severity in ('good', 'info', 'warn', 'bad')),
  sort integer not null default 0,
  message text not null
);
create index if not exists channel_agent_insights_run_idx on public.channel_agent_insights (run_id);

alter table public.channel_universe enable row level security;
alter table public.channel_targets enable row level security;
alter table public.channel_agent_runs enable row level security;
alter table public.channel_agent_stats enable row level security;
alter table public.channel_agent_insights enable row level security;

drop policy if exists "anyone reads universe" on public.channel_universe;
create policy "anyone reads universe" on public.channel_universe for select to anon, authenticated using (true);
drop policy if exists "admins manage universe" on public.channel_universe;
create policy "admins manage universe" on public.channel_universe for all to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

drop policy if exists "anyone reads targets" on public.channel_targets;
create policy "anyone reads targets" on public.channel_targets for select to anon, authenticated using (true);
drop policy if exists "admins manage targets" on public.channel_targets;
create policy "admins manage targets" on public.channel_targets for all to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

drop policy if exists "anyone reads agent runs" on public.channel_agent_runs;
create policy "anyone reads agent runs" on public.channel_agent_runs for select to anon, authenticated using (true);
drop policy if exists "anyone reads agent stats" on public.channel_agent_stats;
create policy "anyone reads agent stats" on public.channel_agent_stats for select to anon, authenticated using (true);
drop policy if exists "anyone reads agent insights" on public.channel_agent_insights;
create policy "anyone reads agent insights" on public.channel_agent_insights for select to anon, authenticated using (true);

-- ---------- helpers ----------
create or replace function public.channel_of(p_channel text, p_type text)
returns text language sql immutable set search_path = '' as $$
  select case
    when coalesce(p_type, '') ~* '(blinkit|zepto|swiggy|instamart|bb ?now|bigbasket|minutes)' then 'Quick Commerce'
    when coalesce(p_channel, '') ~* 'e.?com' then 'E-Commerce'
    when coalesce(p_channel, '') ~* 'standalone' then 'MT Standalone'
    when coalesce(p_channel, '') ~* 'regional' then 'MT Regional'
    when coalesce(p_channel, '') ~* 'national' then 'MT National'
    when coalesce(p_channel, '') ~* 'general' then 'General Trade'
    else 'Others' end
$$;

create or replace function public.region_of(p_region text)
returns text language sql immutable set search_path = '' as $$
  select case
    when coalesce(p_region, '') ~* '^ncr' then 'Delhi NCR'
    when coalesce(p_region, '') ~* '^wup' then 'W-UP'
    when coalesce(p_region, '') ~* '^chd' then 'Chandigarh'
    when coalesce(p_region, '') ~* '^guj' then 'Gujarat'
    when coalesce(p_region, '') ~* '^ban' then 'Bangalore'
    when nullif(trim(coalesce(p_region, '')), '') is null then 'Unassigned'
    else initcap(p_region) end
$$;

create or replace function public.lakh(p numeric)
returns text language sql immutable set search_path = '' as $$
  select '₹' || to_char(round(coalesce(p, 0), 2), 'FM999,990.00') || ' L'
$$;

-- ---------- MT Standalone stores on the map (OpenStreetMap) ----------
create extension if not exists pg_trgm with schema extensions;

-- latest DCR outlet list (internal: admins only)
create table if not exists public.dcr_outlets (
  outlet_id text primary key,
  outlet_name text,
  address text,
  city text,
  region text,
  channel text,
  billed_mtd boolean not null default false,
  billed_ytd boolean not null default false
);
alter table public.dcr_outlets enable row level security;
drop policy if exists "admins read dcr outlets" on public.dcr_outlets;
create policy "admins read dcr outlets" on public.dcr_outlets for select to authenticated using ((select public.is_admin()));

-- areas the agent searches; dcr_cities ties DCR "Actual City" values to the area (null = whole region)
create table if not exists public.mt_universe_cities (
  city text primary key,
  region text not null,
  bbox numeric[] not null,                   -- south, west, north, east
  dcr_cities text[],
  enabled boolean not null default true,
  sort integer not null default 0
);
alter table public.mt_universe_cities enable row level security;
drop policy if exists "anyone reads mt cities" on public.mt_universe_cities;
create policy "anyone reads mt cities" on public.mt_universe_cities for select to anon, authenticated using (true);
drop policy if exists "admins manage mt cities" on public.mt_universe_cities;
create policy "admins manage mt cities" on public.mt_universe_cities for all to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

insert into public.mt_universe_cities (city, region, bbox, dcr_cities, sort) values
  ('Delhi',              'Delhi NCR',  '{28.40,76.84,28.89,77.35}', '{Delhi,New Delhi}', 1),
  ('Noida',              'Delhi NCR',  '{28.39,77.29,28.65,77.52}', '{Noida}', 2),
  ('Ghaziabad',          'Delhi NCR',  '{28.60,77.34,28.76,77.55}', '{Ghaziabad,Sahibabad}', 3),
  ('Gurgaon',            'Delhi NCR',  '{28.36,76.93,28.54,77.13}', '{Gurgaon,Gurugram}', 4),
  ('Faridabad',          'Delhi NCR',  '{28.30,77.24,28.48,77.35}', '{Faridabad}', 5),
  ('Meerut',             'W-UP',       '{28.93,77.62,29.06,77.77}', '{Meerut}', 6),
  ('Agra',               'W-UP',       '{27.12,77.90,27.25,78.10}', '{Agra}', 7),
  ('Moradabad',          'W-UP',       '{28.79,78.70,28.89,78.84}', '{Moradabad}', 8),
  ('Aligarh',            'W-UP',       '{27.85,78.03,27.94,78.12}', '{Aligarh}', 9),
  ('Muzaffarnagar',      'W-UP',       '{29.43,77.67,29.50,77.75}', '{Muzaffarnagar}', 10),
  ('Saharanpur',         'W-UP',       '{29.93,77.50,30.00,77.59}', '{Saharanpur}', 11),
  ('Bulandshahr',        'W-UP',       '{28.38,77.82,28.43,77.89}', '{Bulandshahr}', 12),
  ('Chandigarh Tricity', 'Chandigarh', '{30.62,76.65,30.80,76.90}', null, 13),
  ('Ahmedabad',          'Gujarat',    '{22.95,72.47,23.13,72.69}', '{Ahmedabad,Gandhinagar}', 14),
  ('Surat',              'Gujarat',    '{21.10,72.74,21.25,72.92}', '{Surat}', 15),
  ('Bangalore',          'Bangalore',  '{12.83,77.45,13.10,77.75}', '{Bangalore,Bengaluru}', 16)
on conflict (city) do nothing;

-- every named grocery-type shop found on OpenStreetMap, with its DCR match
create table if not exists public.mt_universe_stores (
  osm_key text primary key,                  -- e.g. node/123
  city text not null references public.mt_universe_cities(city) on delete cascade,
  region text not null,
  name text not null,
  brand text,
  shop text,                                 -- supermarket / department_store / convenience / general
  address text,
  lat double precision,
  lon double precision,
  segment text not null default 'MT Standalone',   -- or 'Chain' / 'Kirana / convenience'
  in_dcr boolean not null default false,
  dcr_outlet_id text,
  dcr_channel text,
  dcr_billed_ytd boolean,
  match_score numeric,
  seen_at timestamptz not null default now()
);
create index if not exists mt_universe_stores_city_idx on public.mt_universe_stores (city);
alter table public.mt_universe_stores enable row level security;
drop policy if exists "anyone reads mt stores" on public.mt_universe_stores;
create policy "anyone reads mt stores" on public.mt_universe_stores for select to anon, authenticated using (true);

create table if not exists public.mt_universe_runs (
  id bigint generated always as identity primary key,
  city text not null,
  found integer not null default 0,
  ran_at timestamptz not null default now(),
  error text
);
alter table public.mt_universe_runs enable row level security;
drop policy if exists "anyone reads mt runs" on public.mt_universe_runs;
create policy "anyone reads mt runs" on public.mt_universe_runs for select to anon, authenticated using (true);

create or replace function public.store_key(p text)
returns text language sql immutable set search_path = '' as $$
  select coalesce(nullif(trim(regexp_replace(regexp_replace(lower(coalesce(p, '')),
    '\m(the|m/s|pvt|ltd|private|limited|store|stores|super|market|supermarket|supermart|mart|general|departmental|department|provision|provisions|kirana|and|co|shop|retail|enterprises|traders|new)\M', ' ', 'g'),
    '[^a-z0-9]+', ' ', 'g')), ''), trim(regexp_replace(lower(coalesce(p, '')), '[^a-z0-9]+', ' ', 'g')))
$$;

-- label chains vs standalone stores, then match each found store to a DCR outlet in the same area
create or replace function public.mt_universe_match(p_city text default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  update public.mt_universe_stores s set segment = case
      when concat_ws(' ', s.name, s.brand) ~* '(reliance|smart bazaar|smart point|jiomart|d-?mart|\mmore\M|spencer|big bazaar|easyday|easy day|24 ?seven|star bazaar|nature.?s basket|vishal mega|v-?mart|metro cash|best price|walmart|\mspar\M|lulu|ratnadeep|heritage fresh|modern bazaar|le marche|foodhall|hypercity|big ?basket|bbdaily|zudio|max hyper|trent|osia|apna mart|mother dairy|safal|amul)' then 'Chain'
      when s.shop in ('supermarket', 'department_store') then 'MT Standalone'
      else 'Kirana / convenience' end
  where p_city is null or s.city = p_city;

  update public.mt_universe_stores s set in_dcr = false, dcr_outlet_id = null, dcr_channel = null, dcr_billed_ytd = null, match_score = null
  where p_city is null or s.city = p_city;

  with c as (
    select s.osm_key, o.outlet_id, o.channel, o.billed_ytd,
           extensions.similarity(public.store_key(s.name), public.store_key(o.outlet_name)) as sc,
           row_number() over (partition by s.osm_key order by extensions.similarity(public.store_key(s.name), public.store_key(o.outlet_name)) desc) as rk
    from public.mt_universe_stores s
    join public.mt_universe_cities ct on ct.city = s.city
    join public.dcr_outlets o on o.region = ct.region
      and (ct.dcr_cities is null or lower(trim(o.city)) = any (select lower(x) from unnest(ct.dcr_cities) x))
    where (p_city is null or s.city = p_city)
      and (extensions.similarity(public.store_key(s.name), public.store_key(o.outlet_name)) >= 0.55
           or (length(public.store_key(s.name)) >= 5 and length(public.store_key(o.outlet_name)) >= 5
               and (position(public.store_key(s.name) in public.store_key(o.outlet_name)) > 0
                    or position(public.store_key(o.outlet_name) in public.store_key(s.name)) > 0)))
  )
  update public.mt_universe_stores s set in_dcr = true, dcr_outlet_id = c.outlet_id, dcr_channel = c.channel,
         dcr_billed_ytd = c.billed_ytd, match_score = round(c.sc::numeric, 2)
  from c where c.rk = 1 and c.osm_key = s.osm_key;
  get diagnostics n = row_count;
  if p_city is not null then
    perform public.channel_agent_insights_for(r.id) from (select max(id) id from public.channel_agent_runs) r where r.id is not null;
  end if;
  return n;
end $$;
revoke all on function public.mt_universe_match(text) from public, anon, authenticated;
grant execute on function public.mt_universe_match(text) to service_role;

-- ---------- insights (re-run whenever targets or potential change) ----------
create or replace function public.channel_agent_insights_for(p_run bigint)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  r public.channel_agent_runs;
  c record; g record;
  dim integer; elapsed numeric; proj numeric; pct numeric; n integer := 0;
  tot record;
begin
  select * into r from public.channel_agent_runs where id = p_run;
  if not found then return 0; end if;
  delete from public.channel_agent_insights where run_id = p_run;
  dim := extract(day from (r.data_month + interval '1 month - 1 day'))::int;
  elapsed := greatest(1, least(dim, extract(day from r.data_date)::int));

  for c in
    select s.*, u.potential_outlets, t.value_lakh as t_value, t.billed_outlets as t_billed,
           row_number() over (order by s.value_mtd desc, s.outlets desc) as rk
    from public.channel_agent_stats s
    left join public.channel_universe u on u.channel = s.channel
    left join public.channel_targets t on t.channel = s.channel and t.month = r.data_month
    where s.run_id = p_run and s.region = 'All' and s.channel <> 'Others' and s.outlets > 0
  loop
    -- coverage of the universe
    pct := round(100.0 * c.billed_mtd / nullif(c.outlets, 0), 1);
    insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
      (p_run, c.channel, case when c.billed_mtd >= c.billed_prev then 'good' else 'warn' end, c.rk * 100 + 1,
       format('%s of %s mapped outlets billed in %s (%s%% coverage), vs %s in %s.',
         to_char(c.billed_mtd, 'FM999,999'), to_char(c.outlets, 'FM999,999'), r.month_label, pct,
         to_char(c.billed_prev, 'FM999,999'), coalesce(r.prev_label, 'last month')));
    n := n + 1;

    -- value target
    if c.t_value is not null and c.t_value > 0 then
      proj := round(c.value_mtd / elapsed * dim, 2);
      pct := round(100.0 * c.value_mtd / c.t_value, 0);
      insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
        (p_run, c.channel,
         case when proj >= c.t_value then 'good' when proj >= 0.8 * c.t_value then 'warn' else 'bad' end, c.rk * 100 + 2,
         case when elapsed >= dim then
           format('Value %s against a %s target (%s%%).', public.lakh(c.value_mtd), public.lakh(c.t_value), pct)
         else
           format('Value %s of %s target (%s%%) after %s of %s days; at this pace the month ends near %s.',
             public.lakh(c.value_mtd), public.lakh(c.t_value), pct, elapsed, dim, public.lakh(proj)) end);
      n := n + 1;
    end if;

    -- billed-outlet target
    if c.t_billed is not null and c.t_billed > 0 then
      pct := round(100.0 * c.billed_mtd / c.t_billed, 0);
      insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
        (p_run, c.channel,
         case when c.billed_mtd >= c.t_billed then 'good' when c.billed_mtd::numeric / elapsed * dim >= c.t_billed then 'warn' else 'bad' end, c.rk * 100 + 3,
         format('%s of %s target billed outlets (%s%%); %s more needed.',
           to_char(c.billed_mtd, 'FM999,999'), to_char(c.t_billed, 'FM999,999'), pct,
           to_char(greatest(0, c.t_billed - c.billed_mtd), 'FM999,999')));
      n := n + 1;
    end if;

    -- market potential
    if c.potential_outlets is not null and c.potential_outlets > 0 then
      pct := round(100.0 * c.outlets / c.potential_outlets, 1);
      insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
        (p_run, c.channel, case when pct >= 60 then 'good' when pct >= 25 then 'info' else 'warn' end, c.rk * 100 + 4,
         format('Universe penetration %s%%: %s of %s potential outlets mapped, %s still to onboard.',
           pct, to_char(c.outlets, 'FM999,999'), to_char(c.potential_outlets, 'FM999,999'),
           to_char(greatest(0, c.potential_outlets - c.outlets), 'FM999,999')));
      n := n + 1;
    end if;

    -- outlets that stopped buying
    if c.lapsed > 0 then
      insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
        (p_run, c.channel, 'warn', c.rk * 100 + 5,
         format('%s outlets billed in %s but not yet in %s. Revisit them first.',
           to_char(c.lapsed, 'FM999,999'), coalesce(r.prev_label, 'last month'), r.month_label));
      n := n + 1;
    end if;

    -- never billed
    if c.never_billed > 0 and c.never_billed >= 0.3 * c.outlets then
      insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
        (p_run, c.channel, 'warn', c.rk * 100 + 6,
         format('%s mapped outlets (%s%%) have not billed at all this year.',
           to_char(c.never_billed, 'FM999,999'), round(100.0 * c.never_billed / c.outlets, 0)));
      n := n + 1;
    end if;

    -- regions with a universe but no billing this month
    for g in
      select region, outlets from public.channel_agent_stats
      where run_id = p_run and channel = c.channel and region <> 'All' and outlets >= 20 and billed_mtd = 0
      order by outlets desc
    loop
      insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
        (p_run, c.channel, 'bad', c.rk * 100 + 7,
         format('%s: %s outlets mapped, none billed in %s.', g.region, to_char(g.outlets, 'FM999,999'), r.month_label));
      n := n + 1;
    end loop;

    -- concentration
    if c.value_mtd > 0 then
      select region, value_mtd into g from public.channel_agent_stats
      where run_id = p_run and channel = c.channel and region <> 'All' order by value_mtd desc limit 1;
      if found and g.value_mtd >= 0.6 * c.value_mtd and exists (
        select 1 from public.channel_agent_stats where run_id = p_run and channel = c.channel and region not in ('All', g.region) and outlets > 0) then
        insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
          (p_run, c.channel, 'info', c.rk * 100 + 8,
           format('%s brings %s%% of %s value; other regions are under-used.', g.region,
             round(100.0 * g.value_mtd / c.value_mtd, 0), r.month_label));
        n := n + 1;
      end if;
    end if;
  end loop;

  -- stores on the map that the DCR does not cover yet
  for g in
    select region, count(*) filter (where not in_dcr) as new_n, count(*) as all_n
    from public.mt_universe_stores where segment = 'MT Standalone'
    group by region having count(*) filter (where not in_dcr) > 0
    order by 2 desc
  loop
    insert into public.channel_agent_insights (run_id, channel, severity, sort, message)
    select p_run, 'MT Standalone', 'info',
           coalesce((select rk from (select channel, row_number() over (order by value_mtd desc, outlets desc) rk
                     from public.channel_agent_stats where run_id = p_run and region = 'All' and channel <> 'Others' and outlets > 0) z
                     where z.channel = 'MT Standalone'), 9) * 100 + 9,
           format('%s: %s standalone supermarkets found on OpenStreetMap are not in your DCR (of %s found). See the Universe page for names.',
             g.region, to_char(g.new_n, 'FM999,999'), to_char(g.all_n, 'FM999,999'));
    n := n + 1;
  end loop;

  -- headline across channels
  select sum(outlets) o, sum(billed_mtd) b, sum(billed_prev) bp, sum(value_mtd) v into tot
  from public.channel_agent_stats where run_id = p_run and region = 'All';
  select channel, value_mtd into g from public.channel_agent_stats
  where run_id = p_run and region = 'All' order by value_mtd desc limit 1;
  if tot.o is not null then
    insert into public.channel_agent_insights (run_id, channel, severity, sort, message) values
      (p_run, 'All', case when tot.b >= tot.bp then 'good' else 'warn' end, 0,
       format('Universe %s outlets; %s billed in %s (%s%%). %s leads with %s%% of value.',
         to_char(tot.o, 'FM999,999'), to_char(tot.b, 'FM999,999'), r.month_label,
         round(100.0 * tot.b / nullif(tot.o, 0), 1), g.channel,
         coalesce(round(100.0 * g.value_mtd / nullif(tot.v, 0), 0), 0)));
    n := n + 1;
  end if;
  return n;
end $$;

-- ---------- the agent ----------
create or replace function public.run_channel_agent(p_upload uuid default null)
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  up public.uploads;
  hdr jsonb; hdr_at bigint;
  c_region int; c_channel int; c_type int; c_status int; c_outlet int; c_name int; c_addr int; c_city int;
  c_bill int; c_bill_prev int; c_val int; c_val_prev int; c_bill_ytd int; c_val_ytd int;
  lbl text; lbl_prev text; m date; d date; dtxt text; run bigint;
begin
  if auth.role() = 'authenticated' and not public.is_admin() then
    raise exception 'admins only';
  end if;

  if p_upload is null then
    select u.* into up from public.uploads u
    where exists (select 1 from public.excel_sheets s where s.upload_id = u.id and s.sheet_name ilike 'Retailer SKU Wise Value%')
    order by u.uploaded_at desc limit 1;
  else
    select * into up from public.uploads where id = p_upload;
  end if;
  if up.id is null then return null; end if;

  create temp table if not exists _ca_rows (seq bigint, v jsonb) on commit drop;
  truncate _ca_rows;
  insert into _ca_rows
  select s.chunk_index::bigint * 1000000 + r.ord, r.val
  from public.excel_sheets s, lateral jsonb_array_elements(s.rows) with ordinality r(val, ord)
  where s.upload_id = up.id and s.sheet_name ilike 'Retailer SKU Wise Value%';

  select seq, v into hdr_at, hdr from _ca_rows
  where v @> '["Channel"]' and exists (select 1 from jsonb_array_elements_text(v) x where x ilike 'outlet_id')
  order by seq limit 1;
  if hdr is null then return null; end if;

  select min(i - 1) filter (where t ilike 'region'),
         min(i - 1) filter (where t ilike 'channel'),
         min(i - 1) filter (where t ilike 'type'),
         min(i - 1) filter (where t ilike 'store active status'),
         min(i - 1) filter (where t ilike 'outlet_id'),
         min(i - 1) filter (where t ilike 'outlet_name'),
         min(i - 1) filter (where t ilike 'outlet_address'),
         min(i - 1) filter (where t ilike 'actual city%'),
         min(i - 1) filter (where t ilike 'billed store overall%'),
         min(i - 1) filter (where t ilike 'value overall%')
  into c_region, c_channel, c_type, c_status, c_outlet, c_name, c_addr, c_city, c_bill_ytd, c_val_ytd
  from jsonb_array_elements_text(hdr) with ordinality h(t, i);

  -- monthly "<Mon> Billed" columns run newest first; "Sale Value" columns run oldest first
  select (array_agg(i - 1 order by i))[1], (array_agg(i - 1 order by i))[2],
         (array_agg(t order by i))[1], (array_agg(t order by i))[2]
  into c_bill, c_bill_prev, lbl, lbl_prev
  from jsonb_array_elements_text(hdr) with ordinality h(t, i) where t ~* '^[a-z]+ billed$';
  select (array_agg(i - 1 order by i desc))[1], (array_agg(i - 1 order by i desc))[2]
  into c_val, c_val_prev
  from jsonb_array_elements_text(hdr) with ordinality h(t, i) where t ~* 'sale value' and t !~* 'overall';
  if c_channel is null or c_bill is null then return null; end if;

  lbl := initcap(left(regexp_replace(lbl, '\s*billed$', '', 'i'), 3));
  lbl_prev := initcap(left(regexp_replace(lbl_prev, '\s*billed$', '', 'i'), 3));
  m := to_date(lbl || ' ' || extract(year from up.uploaded_at)::int, 'Mon YYYY');
  if m > up.uploaded_at::date then m := (m - interval '1 year')::date; end if;

  -- "as of" day from the summary sheet heading, e.g. "Today Oli Ohh Summary (30 Nov)"
  select (regexp_match(x, '\((\d{1,2}) ?([A-Za-z]{3})'))[1] into dtxt
  from public.excel_sheets s, lateral jsonb_array_elements(s.rows) r(val), lateral jsonb_array_elements_text(r.val) x
  where s.upload_id = up.id and s.sheet_name ilike 'Oli Ohh' and x ~* 'summary \(\d{1,2} ?[A-Za-z]{3}' limit 1;
  d := coalesce(m + (dtxt::int - 1), least((up.uploaded_at::date - 1), (m + interval '1 month - 1 day')::date));

  insert into public.channel_agent_runs (upload_id, data_month, data_date, month_label, prev_label)
  values (up.id, m, d, lbl, lbl_prev) returning id into run;

  -- outlet-level snapshot of the latest DCR, used to match stores found on the map
  delete from public.dcr_outlets where true;
  insert into public.dcr_outlets (outlet_id, outlet_name, address, city, region, channel, billed_mtd, billed_ytd)
  select distinct on (v ->> c_outlet) v ->> c_outlet, v ->> c_name, v ->> c_addr, v ->> c_city,
         public.region_of(v ->> c_region), public.channel_of(v ->> c_channel, v ->> c_type),
         case when (v ->> c_bill) ~ '^-?[0-9.]+$' then (v ->> c_bill)::numeric else 0 end > 0,
         case when (v ->> c_bill_ytd) ~ '^-?[0-9.]+$' then (v ->> c_bill_ytd)::numeric else 0 end > 0
  from _ca_rows
  where seq > hdr_at and nullif(trim(coalesce(v ->> c_outlet, '')), '') is not null
  order by v ->> c_outlet, seq;

  with o as (
    select public.channel_of(v ->> c_channel, v ->> c_type) as channel,
           public.region_of(v ->> c_region) as region,
           coalesce(v ->> c_status, '') ilike 'active%' as active,
           case when (v ->> c_bill) ~ '^-?[0-9.]+$' then (v ->> c_bill)::numeric else 0 end > 0 as b_mtd,
           case when (v ->> c_bill_prev) ~ '^-?[0-9.]+$' then (v ->> c_bill_prev)::numeric else 0 end > 0 as b_prev,
           case when (v ->> c_bill_ytd) ~ '^-?[0-9.]+$' then (v ->> c_bill_ytd)::numeric else 0 end > 0 as b_ytd,
           case when (v ->> c_val) ~ '^-?[0-9.eE+-]+$' then (v ->> c_val)::numeric else 0 end / 1e5 as v_mtd,
           case when (v ->> c_val_prev) ~ '^-?[0-9.eE+-]+$' then (v ->> c_val_prev)::numeric else 0 end / 1e5 as v_prev,
           case when (v ->> c_val_ytd) ~ '^-?[0-9.eE+-]+$' then (v ->> c_val_ytd)::numeric else 0 end / 1e5 as v_ytd
    from _ca_rows
    where seq > hdr_at and nullif(trim(coalesce(v ->> c_outlet, '')), '') is not null
  )
  insert into public.channel_agent_stats
    (run_id, channel, region, outlets, active, billed_mtd, billed_prev, billed_ytd, lapsed, never_billed, value_mtd, value_prev, value_ytd)
  select run, channel, coalesce(region, 'All'), count(*), count(*) filter (where active),
         count(*) filter (where b_mtd), count(*) filter (where b_prev), count(*) filter (where b_ytd or b_mtd),
         count(*) filter (where b_prev and not b_mtd), count(*) filter (where not b_ytd and not b_mtd),
         round(sum(v_mtd), 4), round(sum(v_prev), 4), round(sum(v_ytd), 4)
  from o group by grouping sets ((channel, region), (channel));

  -- keep the last 60 runs
  delete from public.channel_agent_runs where id in (
    select id from public.channel_agent_runs order by id desc offset 60);

  perform public.mt_universe_match(null);
  perform public.channel_agent_insights_for(run);
  return run;
end $$;

revoke all on function public.run_channel_agent(uuid) from public, anon;
grant execute on function public.run_channel_agent(uuid) to authenticated;
revoke all on function public.channel_agent_insights_for(bigint) from public, anon, authenticated;

-- ---------- automation ----------
-- 1) every DCR upload: admin.html marks an upload 'analysed' once all sheets are stored
create or replace function public.trg_channel_agent_on_upload()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'analysed' and old.status is distinct from 'analysed' then
    begin
      perform public.run_channel_agent(new.id);
    exception when others then
      raise warning 'channel agent failed for upload %: %', new.id, sqlerrm;
    end;
  end if;
  return new;
end $$;
drop trigger if exists channel_agent_on_upload on public.uploads;
create trigger channel_agent_on_upload after update of status on public.uploads
  for each row execute function public.trg_channel_agent_on_upload();

-- 2) targets or market potential edited: rewrite the latest run's insights
create or replace function public.trg_channel_agent_on_inputs()
returns trigger language plpgsql security definer set search_path = '' as $$
declare r bigint;
begin
  select max(id) into r from public.channel_agent_runs;
  if r is not null then perform public.channel_agent_insights_for(r); end if;
  return null;
end $$;
drop trigger if exists channel_agent_on_targets on public.channel_targets;
create trigger channel_agent_on_targets after insert or update or delete on public.channel_targets
  for each statement execute function public.trg_channel_agent_on_inputs();
drop trigger if exists channel_agent_on_universe on public.channel_universe;
create trigger channel_agent_on_universe after insert or update or delete on public.channel_universe
  for each statement execute function public.trg_channel_agent_on_inputs();

-- seed the channel list so the inputs page shows every channel
insert into public.channel_universe (channel) values
  ('Quick Commerce'), ('MT Standalone'), ('General Trade'), ('MT Regional'), ('E-Commerce'), ('MT National')
on conflict (channel) do nothing;

-- first run on the latest DCR already in Supabase
select public.run_channel_agent();
