-- Aakhil Homes: run once in Supabase > SQL Editor on a new project
create extension if not exists pg_cron;

-- TABLES ---------------------------------------------------------------
create table flats (
  id uuid primary key default gen_random_uuid(),
  flat_no text not null unique,
  owner_name text,
  email text unique check (email = lower(email)),
  phone text,
  active boolean not null default true
);

create table app_roles (
  role text primary key check (role in ('admin','financer')),
  email text not null check (email = lower(email))
);

create table settings (
  id int primary key default 1 check (id = 1),
  maintenance numeric not null default 2000,
  due_day int not null default 10 check (due_day between 1 and 28),
  late_fee numeric not null default 50,
  opening_balance numeric not null default 0,
  upi_id text,
  allow_self_approval boolean not null default true
);

create table charges (
  id uuid primary key default gen_random_uuid(),
  flat_id uuid not null references flats,
  kind text not null check (kind in ('maintenance','adhoc','late_fee')),
  title text not null,
  period date,                              -- month, for maintenance
  amount numeric not null check (amount >= 0),
  due_date date not null,
  waived boolean not null default false,
  parent_id uuid unique references charges, -- one late fee per bill
  created_at timestamptz not null default now(),
  unique (flat_id, kind, period)
);

create table payments (
  id uuid primary key default gen_random_uuid(),
  flat_id uuid not null references flats,
  amount numeric not null check (amount > 0),
  paid_on date not null default current_date,
  method text not null default 'upi' check (method in ('upi','cash','bank','adjustment')),
  utr text,
  proof_path text,
  note text,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  submitted_by text not null,
  reviewed_by text,
  reviewed_at timestamptz,
  review_note text,
  created_at timestamptz not null default now()
);
create unique index one_utr on payments (utr) where status <> 'rejected' and utr <> '';

create table expenses (
  id uuid primary key default gen_random_uuid(),
  spent_on date not null default current_date,
  category text not null,
  amount numeric not null check (amount > 0),
  bill_path text,
  note text,
  entered_by text not null
);

-- HELPERS ---------------------------------------------------------------
create function my_email() returns text language sql stable as
$$ select lower(coalesce(auth.jwt()->>'email','')) $$;

create function has_role(r text) returns boolean language sql stable security definer set search_path = public as
$$ select exists(select 1 from app_roles where role = r and email = my_email()) $$;

create function is_staff() returns boolean language sql stable security definer set search_path = public as
$$ select has_role('admin') or has_role('financer') $$;

create function owns_flat(f uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists(select 1 from flats where id = f and email = my_email() and active) $$;

create function is_member() returns boolean language sql stable security definer set search_path = public as
$$ select is_staff() or exists(select 1 from flats where email = my_email() and active) $$;

-- ROW LEVEL SECURITY ----------------------------------------------------
alter table flats enable row level security;
alter table app_roles enable row level security;
alter table settings enable row level security;
alter table charges enable row level security;
alter table payments enable row level security;
alter table expenses enable row level security;

create policy read_flats on flats for select using (email = my_email() or is_staff());
create policy admin_flats on flats for all using (has_role('admin')) with check (has_role('admin'));

create policy read_roles on app_roles for select using (is_member());
create policy admin_roles on app_roles for all using (has_role('admin')) with check (has_role('admin'));

create policy read_settings on settings for select using (is_member());
create policy staff_settings on settings for update using (is_staff()) with check (is_staff());

create policy read_charges on charges for select using (owns_flat(flat_id) or is_staff());
create policy staff_charges on charges for all using (is_staff()) with check (is_staff());

create policy read_payments on payments for select using (owns_flat(flat_id) or is_staff());
-- New payments are always pending. Only review_payment() can change them.
create policy add_payment on payments for insert with check (
  status = 'pending' and submitted_by = my_email()
  and reviewed_by is null and reviewed_at is null
  and ((owns_flat(flat_id) and method <> 'adjustment') or has_role('financer'))
);

create policy read_expenses on expenses for select using (is_member());
create policy staff_expenses on expenses for all using (is_staff()) with check (is_staff());

revoke all on all tables in schema public from anon;
grant select, insert, update, delete on all tables in schema public to authenticated;

-- APPROVAL --------------------------------------------------------------
create function review_payment(p uuid, approve boolean, remark text default null)
returns void language plpgsql security definer set search_path = public as $$
declare pay payments;
begin
  if not has_role('financer') then raise exception 'Only the financer can review'; end if;
  select * into pay from payments where id = p and status = 'pending' for update;
  if not found then raise exception 'Payment is not pending'; end if;
  if (pay.submitted_by = my_email() or owns_flat(pay.flat_id))
     and not (select allow_self_approval from settings) then
    raise exception 'You cannot approve your own payment';
  end if;
  update payments set status = case when approve then 'approved' else 'rejected' end,
    reviewed_by = my_email(), reviewed_at = now(), review_note = remark
  where id = p;
end $$;

-- BILLING ---------------------------------------------------------------
create function run_daily() returns void language plpgsql security definer set search_path = public as $$
declare today date := (now() at time zone 'Asia/Kolkata')::date;
        month date := date_trunc('month', today)::date;
begin
  -- Catches up if the 1st was missed (e.g. the project was paused)
  insert into charges (flat_id, kind, title, period, amount, due_date)
  select f.id, 'maintenance', 'Maintenance ' || to_char(month,'Mon YYYY'), month,
         s.maintenance, month + (s.due_day - 1)
  from flats f, settings s where f.active
  on conflict (flat_id, kind, period) do nothing;

  -- Late fee if payments made by the due date don't cover this bill and earlier ones
  insert into charges (flat_id, kind, title, amount, due_date, parent_id)
  select c.flat_id, 'late_fee', 'Late fee: ' || c.title, s.late_fee, today, c.id
  from charges c, settings s
  where c.kind <> 'late_fee' and not c.waived and c.due_date < today and s.late_fee > 0
    and (select coalesce(sum(p.amount),0) from payments p
         where p.flat_id = c.flat_id and p.status <> 'rejected' and p.paid_on <= c.due_date)
      < (select sum(x.amount) from charges x
         where x.flat_id = c.flat_id and not x.waived
           and (x.due_date, x.created_at) <= (c.due_date, c.created_at))
  on conflict (parent_id) do nothing;
end $$;
revoke execute on function run_daily() from public, anon, authenticated;

-- Ad hoc request (lift etc.): same amount for every active flat
create function request_adhoc(title text, per_flat numeric, due date)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_staff() then raise exception 'Not allowed'; end if;
  insert into charges (flat_id, kind, title, amount, due_date)
  select id, 'adhoc', request_adhoc.title, per_flat, due from flats where active;
end $$;

-- SOCIETY TOTALS (visible to all members) -------------------------------
create function society_summary()
returns table (collected numeric, spent numeric, balance numeric)
language sql stable security definer set search_path = public as $$
  with c as (select coalesce(sum(amount),0) v from payments
             where status = 'approved' and method <> 'adjustment'),
       e as (select coalesce(sum(amount),0) v from expenses)
  select c.v, e.v, s.opening_balance + c.v - e.v
  from c, e, settings s where is_member()
$$;

-- DAILY JOB: 00:30 India time
select cron.schedule('aakhil-daily', '0 19 * * *', 'select public.run_daily()');

-- PROOF / BILL UPLOADS --------------------------------------------------
-- Paths: <flat_id>/file for payment proofs, bills/file for expense bills
insert into storage.buckets (id, name, public) values ('proofs','proofs',false);

create policy upload_proof on storage.objects for insert to authenticated with check (
  bucket_id = 'proofs' and (public.is_staff() or exists(
    select 1 from public.flats f where f.id::text = (storage.foldername(name))[1]
      and f.email = public.my_email()))
);
create policy view_proof on storage.objects for select to authenticated using (
  bucket_id = 'proofs' and (public.is_staff()
    or ((storage.foldername(name))[1] = 'bills' and public.is_member())
    or exists(select 1 from public.flats f where f.id::text = (storage.foldername(name))[1]
      and f.email = public.my_email()))
);

-- STARTING DATA ---------------------------------------------------------
insert into settings default values;
insert into app_roles values
  ('admin','shuklanikhil546@gmail.com'),
  ('financer','shuklanikhil546@gmail.com');
-- Edit flat numbers, names and emails later in Table Editor
insert into flats (flat_no) select 'Flat ' || n from generate_series(1,9) n;
