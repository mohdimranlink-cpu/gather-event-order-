-- Run this in the Supabase SQL Editor.
-- Employees can create their own Supabase Auth account from the app; never share logins.
-- Passwords are set by the user and must not be stored in this file or the HTML.
-- To allow employee self-registration, enable "Allow new users to sign up" in
-- Supabase Authentication > Settings. For invite-only access, keep it disabled.
-- To avoid sending confirmation links and allow immediate sign-in, disable
-- "Confirm email" in Supabase Authentication > Sign In / Providers > Email.
-- This is a hosted Auth setting and cannot be changed from SQL or the client.
create table if not exists public.event_orders (
  id text primary key,
  owner_id uuid not null references auth.users(id) on delete cascade,
  data jsonb not null,
  updated_at timestamptz not null default now()
);

-- Existing installations may already have the table without owner_id.
alter table public.event_orders
  add column if not exists owner_id uuid references auth.users(id) on delete cascade;

drop trigger if exists lock_event_order_after_submission on public.event_orders;
drop function if exists public.lock_event_order_after_submission();

alter table public.event_orders enable row level security;

grant select, insert, update on public.event_orders to authenticated;
revoke update on public.event_orders from public, anon;
revoke delete on public.event_orders from authenticated;

-- Remove any older permissive policies: PostgreSQL combines permissive
-- policies with OR, so one leftover policy could expose other employees' rows.
do $$
declare
  existing_policy record;
begin
  for existing_policy in
    select policyname
    from pg_policies
    where schemaname = 'public'
      and tablename = 'event_orders'
  loop
    execute format('drop policy %I on public.event_orders', existing_policy.policyname);
  end loop;
end
$$;

create policy "Authenticated employees can view all event orders"
on public.event_orders
for select
to authenticated
using (true);

create policy "Employees can create their own event orders"
on public.event_orders
for insert
to authenticated
with check ((select auth.uid()) = owner_id);

create policy "Employees can update their own event orders"
on public.event_orders
for update
to authenticated
using ((select auth.uid()) = owner_id)
with check ((select auth.uid()) = owner_id);

create table if not exists public.event_order_edit_history (
  id bigint generated always as identity primary key,
  order_id text not null references public.event_orders(id) on delete cascade,
  editor_id uuid references auth.users(id) on delete set null,
  editor_name text not null,
  edited_at timestamptz not null,
  changes jsonb not null
);

create index if not exists event_order_edit_history_order_time_idx
on public.event_order_edit_history (order_id, edited_at desc);

alter table public.event_order_edit_history enable row level security;
revoke all on public.event_order_edit_history from public, anon, authenticated;
grant select on public.event_order_edit_history to authenticated;

drop policy if exists "Authenticated employees can view event order edit history"
on public.event_order_edit_history;
create policy "Authenticated employees can view event order edit history"
on public.event_order_edit_history
for select
to authenticated
using (true);

drop trigger if exists prevent_submitted_event_order_updates on public.event_orders;
drop function if exists public.prevent_submitted_event_order_updates();

drop trigger if exists prevent_event_order_updates on public.event_orders;
drop function if exists public.prevent_event_order_updates();

drop trigger if exists set_event_order_updated_at on public.event_orders;
drop function if exists public.set_event_order_updated_at();

drop trigger if exists record_event_order_edit on public.event_orders;
drop function if exists public.record_event_order_edit();

create function public.record_event_order_edit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  editor_id uuid := auth.uid();
  editor_name text;
  edited_at timestamptz := clock_timestamp();
  changed_fields jsonb;
begin
  select coalesce(
    nullif(trim(concat_ws(' ', user_record.raw_user_meta_data ->> 'first_name',
                               user_record.raw_user_meta_data ->> 'last_name')), ''),
    nullif(trim(user_record.raw_user_meta_data ->> 'full_name'), ''),
    nullif(trim(user_record.raw_user_meta_data ->> 'name'), ''),
    nullif(trim(new.data ->> 'employee'), ''),
    user_record.email,
    editor_id::text
  )
  into editor_name
  from auth.users as user_record
  where user_record.id = editor_id;

  editor_name := coalesce(editor_name, 'System');

  select coalesce(
    jsonb_object_agg(
      changed.key,
      jsonb_build_object('before', old.data -> changed.key, 'after', new.data -> changed.key)
    ),
    '{}'::jsonb
  )
  into changed_fields
  from jsonb_object_keys(old.data || new.data) as changed(key)
  where changed.key not in (
    'id', 'ownerId', 'createdAt', 'updatedAt', 'lastEditedAt', 'lastEditedBy',
    '_notifyTeam', '_deleted'
  )
    and old.data -> changed.key is distinct from new.data -> changed.key;

  new.updated_at := edited_at;
  new.data := jsonb_set(new.data, '{lastEditedAt}', to_jsonb(edited_at), true);
  new.data := jsonb_set(new.data, '{lastEditedBy}', to_jsonb(editor_name), true);

  insert into public.event_order_edit_history (order_id, editor_id, editor_name, edited_at, changes)
  values (new.id, editor_id, editor_name, edited_at, changed_fields);

  return new;
end;
$$;

revoke all on function public.record_event_order_edit() from public, anon, authenticated;
create trigger record_event_order_edit
before update on public.event_orders
for each row
execute function public.record_event_order_edit();

-- Allow signed-in app sessions to receive live order changes through Supabase Realtime.
do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'event_orders'
  ) then
    if not exists (
      select 1 from pg_publication where pubname = 'supabase_realtime'
    ) then
      raise exception 'Supabase Realtime publication is unavailable.';
    end if;
    execute 'alter publication supabase_realtime add table public.event_orders';
  end if;
end
$$;

-- Each opted-in browser or installed PWA registers its own push endpoint.
create table if not exists public.event_push_subscriptions (
  endpoint text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  p256dh text not null,
  auth text not null,
  language text not null default 'en' check (language in ('en', 'ar')),
  updated_at timestamptz not null default now()
);

alter table public.event_push_subscriptions enable row level security;
grant select, insert, update, delete on public.event_push_subscriptions to authenticated;
grant select, delete on public.event_push_subscriptions to service_role;

drop policy if exists "Employees can view their own push subscriptions" on public.event_push_subscriptions;
create policy "Employees can view their own push subscriptions"
on public.event_push_subscriptions
for select
to authenticated
using ((select auth.uid()) = user_id);

drop policy if exists "Employees can create their own push subscriptions" on public.event_push_subscriptions;
create policy "Employees can create their own push subscriptions"
on public.event_push_subscriptions
for insert
to authenticated
with check ((select auth.uid()) = user_id);

drop policy if exists "Employees can update their own push subscriptions" on public.event_push_subscriptions;
create policy "Employees can update their own push subscriptions"
on public.event_push_subscriptions
for update
to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);

drop policy if exists "Employees can delete their own push subscriptions" on public.event_push_subscriptions;
create policy "Employees can delete their own push subscriptions"
on public.event_push_subscriptions
for delete
to authenticated
using ((select auth.uid()) = user_id);

-- Allocate company-wide, date-based order numbers atomically across employees.
create table if not exists public.event_order_serials (
  order_date date primary key,
  last_number bigint not null check (last_number > 0)
);

alter table public.event_order_serials enable row level security;
revoke all on table public.event_order_serials from public, anon, authenticated;

insert into public.event_order_serials (order_date, last_number)
select
  to_date(substring(data->>'serialNumber' from 1 for 8), 'YYYYMMDD'),
  max(substring(data->>'serialNumber' from 10)::bigint)
from public.event_orders
where data->>'serialNumber' ~ '^[0-9]{8}-[0-9]+$'
group by 1
on conflict (order_date)
do update set last_number = greatest(event_order_serials.last_number, excluded.last_number);

create or replace function public.allocate_event_order_number(p_order_date date)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  allocated_number bigint;
begin
  if auth.uid() is null then
    raise exception 'An authenticated employee is required to allocate an order number.';
  end if;
  if p_order_date is null then
    raise exception 'An order date is required to allocate an order number.';
  end if;

  insert into public.event_order_serials as serial_counter (order_date, last_number)
  values (p_order_date, 1)
  on conflict (order_date)
  do update set last_number = serial_counter.last_number + 1
  returning last_number into allocated_number;

  return to_char(p_order_date, 'YYYYMMDD') || '-' || lpad(allocated_number::text, 3, '0');
end;
$$;

revoke all on function public.allocate_event_order_number(date) from public, anon;
grant execute on function public.allocate_event_order_number(date) to authenticated;

-- Store order photos privately; signed-in employees can view shared orders.
insert into storage.buckets (id, name, public, file_size_limit)
values ('event-order-photos', 'event-order-photos', false, 5242880)
on conflict (id)
do update set public = false, file_size_limit = 5242880;

drop policy if exists "Authenticated employees can view event order photos" on storage.objects;
create policy "Authenticated employees can view event order photos"
on storage.objects
for select
to authenticated
using (bucket_id = 'event-order-photos');

drop policy if exists "Employees can upload their event order photos" on storage.objects;
create policy "Employees can upload their event order photos"
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'event-order-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Employees can delete their event order photos" on storage.objects;
create policy "Employees can delete their event order photos"
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'event-order-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

notify pgrst, 'reload schema';
