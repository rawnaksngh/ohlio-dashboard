-- Latest 3 DCR months on every report table (MT Regional, General Trade, MT Standalone,
-- E-Commerce and Quick Commerce monthly trend).
--
-- Month columns are no longer fixed column numbers. Each mapping keeps its row filter and
-- stores a column token in `cell`, which admin.html resolves against the DCR header row:
--   @M0 case / @M1 billed / @M2 case  -> latest month / 1 back / 2 back
--   @H Billed Store Overall           -> column whose header starts with that text
-- So when the January DCR is uploaded, the tables show Jan, Dec, Nov with no remapping.
-- Run once in the Supabase SQL editor, then press "Re-run" on the latest upload in admin.

begin;

-- 1. Overall columns: find by header (the Dec DCR inserted new month columns before them).
update field_mappings set cell = '@H Billed Store Overall', updated_at = now()
 where page in ('MTregional', 'general-trade', 'mtstandlone') and field_key ~ '\|t0\.[a-z-]+\.c2$';
update field_mappings set cell = '@H Case Overall', updated_at = now()
 where page in ('MTregional', 'general-trade', 'mtstandlone') and field_key ~ '\|t0\.[a-z-]+\.c3$';
update field_mappings set cell = '@H Value Overall', updated_at = now()
 where page in ('MTregional', 'general-trade') and field_key ~ '\|t0\.[a-z-]+\.c4$';

-- 2. Region tables: billed stores + cases for the latest 3 months, one row filter per table row
--    (copied from that row's coverage mapping, c1).
insert into field_mappings (field_key, page, label, sheet, mode, label_col, label_text, value_col, cell,
                            mult, decimals, prefix, suffix, commas, filter_col, filter_text)
select replace(t.field_key, '.c1', '.m' || k || kind), t.page,
       split_part(t.label, ' · ', 1) || ' · ' ||
         case k when 0 then 'Latest month' when 1 then '1 month back' else '2 months back' end ||
         case kind when 'b' then ' billed stores' else ' cases' end,
       t.sheet, 'sum', t.label_col, t.label_text, null,
       '@M' || k || case kind when 'b' then ' billed' else ' case' end,
       1, case kind when 'b' then 0 else 2 end, '', '', t.commas, t.filter_col, t.filter_text
  from field_mappings t, generate_series(0, 2) k, unnest(array['b', 'c']) kind
 where t.page in ('MTregional', 'general-trade', 'mtstandlone') and t.field_key ~ '\|t0\.[a-z-]+\.c1$'
on conflict (field_key) do update set
  label = excluded.label, sheet = excluded.sheet, mode = excluded.mode, label_col = excluded.label_col,
  label_text = excluded.label_text, value_col = null, cell = excluded.cell, mult = excluded.mult,
  decimals = excluded.decimals, prefix = '', suffix = '', commas = excluded.commas,
  filter_col = excluded.filter_col, filter_text = excluded.filter_text, updated_at = now();

-- 3. E-Commerce / Quick Commerce monthly trend: cases for the latest 3 months.
insert into field_mappings (field_key, page, label, sheet, mode, label_col, label_text, value_col, cell,
                            mult, decimals, prefix, suffix, commas, filter_col, filter_text)
select replace(t.field_key, '.c1', '.m' || k || 'c'), t.page,
       t.label_text || ' · ' || case k when 0 then 'Latest month' when 1 then '1 month back' else '2 months back' end || ' cases',
       t.sheet, 'sum', t.label_col, t.label_text, null, '@M' || k || ' case',
       1, 2, '', '', t.commas, t.filter_col, t.filter_text
  from field_mappings t, generate_series(0, 2) k
 where t.page in ('ecommerce', 'quick-commerce') and t.field_key ~ '\|t1\.[a-z-]+\.c1$'
on conflict (field_key) do update set
  label = excluded.label, sheet = excluded.sheet, mode = excluded.mode, label_col = excluded.label_col,
  label_text = excluded.label_text, value_col = null, cell = excluded.cell, mult = 1, decimals = 2,
  prefix = '', suffix = '', commas = excluded.commas, filter_col = excluded.filter_col,
  filter_text = excluded.filter_text, updated_at = now();

-- 4. Retire the old fixed-month cells (Aug–Nov) that the pages no longer show.
delete from field_mappings
 where (page in ('MTregional', 'general-trade') and field_key ~ '\|t0\.[a-z-]+\.c([5-9]|1[0-2])$')
    or (page = 'mtstandlone' and field_key ~ '\|t0\.[a-z-]+\.c([4-9]|1[01])$')
    or (page in ('ecommerce', 'quick-commerce') and field_key ~ '\|t1\.[a-z-]+\.c[1-4]$');
delete from dashboard_values
 where (page in ('MTregional', 'general-trade') and field_key ~ '\|t0\.[a-z-]+\.c([5-9]|1[0-2])$')
    or (page = 'mtstandlone' and field_key ~ '\|t0\.[a-z-]+\.c([4-9]|1[01])$')
    or (page in ('ecommerce', 'quick-commerce') and field_key ~ '\|t1\.[a-z-]+\.c[1-4]$');

commit;
