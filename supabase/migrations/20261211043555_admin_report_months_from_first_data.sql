-- Reports: the month-by-month tables start at the first account, not at the
-- start of a longer period with nothing in it yet.
create or replace function public.admin_report_months(p_from timestamptz)
returns setof timestamptz
language sql
stable
set search_path = ''
as $$
  select generate_series(
    greatest(
      date_trunc('month', coalesce(p_from, '-infinity'::timestamptz)),
      date_trunc('month', coalesce((select min(created_at) from public.profiles), now())),
      date_trunc('month', now()) - interval '23 months'
    ),
    date_trunc('month', now()),
    interval '1 month'
  );
$$;

revoke execute on function public.admin_report_months(timestamptz) from public, anon, authenticated;
