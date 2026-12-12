-- Guard: only the current admin page may publish Excel figures.
--
-- Why: on 12 Dec 2026 the 11 Dec DCR was published from an admin tab still running the
-- pre-5 Dec code. That code ignores the column tokens (@M0 case, @H Billed Store Overall, ...)
-- so every MT Standalone / MT Regional / GT / QC / E-com month column was summed from the
-- wrong column and published as 0 or wrong figures.
--
-- admin.html stamps every Excel-driven write with admin_build = '<ADMIN_BUILD>@<ms>'.
-- This trigger rejects a write that has an upload_id but no stamp, an older stamp, or the
-- stamp left over from the previous write (an old page that never sends the column).
-- When ADMIN_BUILD in admin.html is bumped, bump `need` below too (after the page is live).

alter table public.dashboard_values add column if not exists admin_build text;

create or replace function public.enforce_admin_build() returns trigger
language plpgsql as $$
declare
  need constant text := '2026-12-12';
begin
  if new.upload_id is null then
    return new;                       -- manual / Shopify / undo writes are not from the Excel
  end if;
  if new.admin_build is null
     or split_part(new.admin_build, '@', 1) < need
     or (tg_op = 'UPDATE' and new.admin_build is not distinct from old.admin_build) then
    raise exception 'This admin page is out of date. Reload it (Ctrl+Shift+R) and upload the DCR again.'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

drop trigger if exists dashboard_values_admin_build on public.dashboard_values;
create trigger dashboard_values_admin_build
  before insert or update on public.dashboard_values
  for each row execute function public.enforce_admin_build();
