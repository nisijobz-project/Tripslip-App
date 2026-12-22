-- TripSplit: run once in a NEW, empty Supabase project
begin;
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text, full_name text, display_name text, avatar_url text, avatar_color text,
  nickname text, phone text, bank_code text, bank_account text, account_holder text, qr_url text,
  pay_method text check (pay_method in ('promptpay','bank','qr')),
  free_rule text not null default 'whole',
  created_at timestamptz not null default now());
create table public.trips (
  id uuid primary key default gen_random_uuid(),
  name text not null, start_date date, end_date date,
  currency text not null default 'THB',
  status text not null default 'open' check (status in ('open','closed')),
  owner_id uuid not null references auth.users(id),
  invite_code text not null unique,
  created_at timestamptz not null default now());
create table public.trip_members (
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null,
  role text not null default 'member' check (role in ('owner','member')),
  is_traveler boolean not null default true,
  joined_at timestamptz not null default now(),
  primary key (trip_id, user_id),
  constraint trip_members_user_id_profiles_fkey foreign key (user_id) references public.profiles(id) on delete cascade);
create table public.trip_invites (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid references public.trips(id) on delete cascade,
  email text, status text not null default 'pending',
  created_at timestamptz default now());
create table public.expenses (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  payer_id uuid constraint expenses_payer_id_fkey references public.profiles(id),
  title text not null, category text not null default 'other',
  amount numeric(12,2) not null check (amount > 0),
  split_type text not null default 'equal',
  paid_from_pot boolean not null default false,
  spent_on date not null default current_date,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now());
create table public.expense_shares (
  expense_id uuid not null references public.expenses(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  amount numeric(12,2) not null check (amount >= 0),
  primary key (expense_id, user_id));
create table public.settlements (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  from_user uuid not null references public.profiles(id),
  to_user uuid not null references public.profiles(id),
  amount numeric(12,2) not null check (amount > 0),
  method text not null default 'promptpay',
  confirmed boolean not null default false,
  settled_at timestamptz not null default now(),
  created_at timestamptz default now());
create table public.trip_contributions (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  amount numeric(12,2) not null check (amount > 0),
  note text, created_by uuid references auth.users(id),
  created_at timestamptz not null default now());
create table public.join_requests (
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now(),
  primary key (trip_id, user_id));

create function public.is_trip_member(t uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists(select 1 from trip_members where trip_id = t and user_id = auth.uid()) $$;
create function public.is_trip_owner(t uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists(select 1 from trips where id = t and owner_id = auth.uid()) $$;
create function public.trip_is_open(t uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists(select 1 from trips where id = t and status = 'open') $$;
create function public.shares_a_trip_with(target uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists(select 1 from trip_members a join trip_members b using (trip_id) where a.user_id = auth.uid() and b.user_id = target) $$;
create function public.in_trip(t uuid, u uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists(select 1 from trip_members where trip_id = t and user_id = u) $$;
create function public.can_edit_expense(e uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists(select 1 from expenses x where x.id = e and is_trip_member(x.trip_id) and trip_is_open(x.trip_id)
     and (x.created_by = auth.uid() or x.payer_id = auth.uid() or is_trip_owner(x.trip_id))) $$;

do $$ declare t text; begin
  foreach t in array array['profiles','trips','trip_members','trip_invites','expenses','expense_shares','settlements','trip_contributions','join_requests'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

create policy p_read on public.profiles for select to authenticated using (id = auth.uid() or shares_a_trip_with(id));
create policy p_ins on public.profiles for insert to authenticated with check (id = auth.uid());
create policy p_upd on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

create policy t_read on public.trips for select to authenticated using (owner_id = auth.uid() or is_trip_member(id));
-- only email/Google accounts can create trips, not anonymous joiners
create policy t_ins on public.trips for insert to authenticated with check (
  owner_id = auth.uid() and coalesce((auth.jwt()->>'is_anonymous')::boolean, false) = false);
create policy t_upd on public.trips for update to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());

create policy m_read on public.trip_members for select to authenticated using (user_id = auth.uid() or is_trip_member(trip_id));
create policy m_ins on public.trip_members for insert to authenticated with check (is_trip_owner(trip_id) and user_id = auth.uid());

create policy i_all on public.trip_invites for all to authenticated using (is_trip_owner(trip_id)) with check (is_trip_owner(trip_id));
create policy jr_read on public.join_requests for select to authenticated using (is_trip_owner(trip_id));

create policy e_read on public.expenses for select to authenticated using (is_trip_member(trip_id));
create policy e_ins on public.expenses for insert to authenticated with check (
  is_trip_member(trip_id) and trip_is_open(trip_id) and created_by = auth.uid()
  and (payer_id is null or in_trip(trip_id, payer_id)));
create policy e_upd on public.expenses for update to authenticated using (can_edit_expense(id))
  with check (is_trip_member(trip_id) and trip_is_open(trip_id) and (payer_id is null or in_trip(trip_id, payer_id)));
create policy e_del on public.expenses for delete to authenticated using (can_edit_expense(id));

create policy s_read on public.expense_shares for select to authenticated using (
  exists(select 1 from expenses e where e.id = expense_id and is_trip_member(e.trip_id)));
create policy s_ins on public.expense_shares for insert to authenticated with check (
  can_edit_expense(expense_id) and exists(select 1 from expenses e where e.id = expense_id and in_trip(e.trip_id, expense_shares.user_id)));
create policy s_del on public.expense_shares for delete to authenticated using (can_edit_expense(expense_id));

create policy st_read on public.settlements for select to authenticated using (is_trip_member(trip_id));
create policy st_ins on public.settlements for insert to authenticated with check (
  is_trip_member(trip_id) and from_user = auth.uid() and in_trip(trip_id, to_user));

create policy c_read on public.trip_contributions for select to authenticated using (is_trip_member(trip_id));
create policy c_ins on public.trip_contributions for insert to authenticated with check (
  is_trip_member(trip_id) and trip_is_open(trip_id) and created_by = auth.uid() and in_trip(trip_id, user_id));
create policy c_upd on public.trip_contributions for update to authenticated
  using (trip_is_open(trip_id) and is_trip_member(trip_id) and (created_by = auth.uid() or user_id = auth.uid() or is_trip_owner(trip_id)))
  with check (trip_is_open(trip_id) and is_trip_member(trip_id) and in_trip(trip_id, user_id));
create policy c_del on public.trip_contributions for delete to authenticated
  using (trip_is_open(trip_id) and is_trip_member(trip_id) and (created_by = auth.uid() or user_id = auth.uid() or is_trip_owner(trip_id)));

create function public.request_join(p_code text, p_name text) returns void language plpgsql security definer set search_path = public as $$
declare v_trip uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'name required'; end if;
  select id into v_trip from trips where invite_code = upper(trim(p_code)) and status = 'open';
  if v_trip is null then raise exception 'ไม่พบทริป'; end if;
  update profiles set display_name = left(trim(p_name), 40) where id = auth.uid();
  insert into join_requests (trip_id, user_id, name, status)
  values (v_trip, auth.uid(), left(trim(p_name), 40), case when is_trip_member(v_trip) then 'approved' else 'pending' end)
  on conflict (trip_id, user_id) do update set name = excluded.name, status = excluded.status;
end $$;

create function public.my_join_status(p_code text) returns table (trip_id uuid, status text) language sql security definer set search_path = public as $$
  select r.trip_id, r.status from join_requests r join trips t on t.id = r.trip_id
  where t.invite_code = upper(trim(p_code)) and r.user_id = auth.uid() $$;

create function public.decide_join_request(p_trip uuid, p_user uuid, p_approve boolean) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_trip_owner(p_trip) then raise exception 'owner only'; end if;
  update join_requests set status = case when p_approve then 'approved' else 'rejected' end
  where trip_id = p_trip and user_id = p_user and status = 'pending';
  if found and p_approve then
    insert into trip_members (trip_id, user_id) values (p_trip, p_user) on conflict do nothing;
  end if;
end $$;

create function public.set_traveler(p_trip uuid, p_user uuid, p_value boolean) returns void language plpgsql security definer set search_path = public as $$
begin
  if not (is_trip_owner(p_trip) or (p_user = auth.uid() and is_trip_member(p_trip))) then raise exception 'not allowed'; end if;
  if not trip_is_open(p_trip) then raise exception 'ทริปปิดแล้ว'; end if;
  update trip_members set is_traveler = p_value where trip_id = p_trip and user_id = p_user;
end $$;

create function public.remove_trip_member(p_trip uuid, p_user uuid) returns void language plpgsql security definer set search_path = public as $$
declare v_owner uuid;
begin
  select owner_id into v_owner from trips where id = p_trip;
  if v_owner is null then raise exception 'ไม่พบทริปนี้'; end if;
  if auth.uid() is null or not (auth.uid() = v_owner or auth.uid() = p_user) then raise exception 'ไม่มีสิทธิ์ลบสมาชิกคนนี้'; end if;
  if p_user = v_owner then raise exception 'ลบเจ้าของทริปไม่ได้'; end if;
  if exists (select 1 from expenses where trip_id = p_trip and payer_id = p_user)
     or exists (select 1 from expense_shares s join expenses e on e.id = s.expense_id where e.trip_id = p_trip and s.user_id = p_user and s.amount > 0)
     or exists (select 1 from trip_contributions where trip_id = p_trip and user_id = p_user)
     or exists (select 1 from settlements where trip_id = p_trip and (from_user = p_user or to_user = p_user))
  then raise exception 'HAS_RECORDS'; end if;
  delete from trip_members where trip_id = p_trip and user_id = p_user;
end $$;

create function public.transfer_trip_owner(p_trip uuid, p_new_owner uuid, p_mark_me_away boolean default true) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_trip_owner(p_trip) then raise exception 'เฉพาะเจ้าของทริปเท่านั้นที่โอนได้'; end if;
  if p_new_owner = auth.uid() or not in_trip(p_trip, p_new_owner) then raise exception 'เลือกสมาชิกคนอื่น'; end if;
  update trips set owner_id = p_new_owner where id = p_trip;
  update trip_members set role = 'member', is_traveler = case when p_mark_me_away then false else is_traveler end
    where trip_id = p_trip and user_id = auth.uid();
  update trip_members set role = 'owner' where trip_id = p_trip and user_id = p_new_owner;
end $$;

create function public.delete_trip(p_trip uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_trip_owner(p_trip) then raise exception 'เฉพาะเจ้าของทริปเท่านั้นที่ลบทริปได้'; end if;
  delete from expenses where trip_id = p_trip;
  delete from trips where id = p_trip;
end $$;

revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;

alter publication supabase_realtime add table public.expenses, public.settlements, public.trip_members, public.trip_contributions, public.join_requests;

insert into storage.buckets (id, name, public) values ('qr', 'qr', true) on conflict (id) do nothing;
create policy qr_own on storage.objects for all to authenticated
  using (bucket_id = 'qr' and name = auth.uid()::text || '.jpg')
  with check (bucket_id = 'qr' and name = auth.uid()::text || '.jpg');
commit;
