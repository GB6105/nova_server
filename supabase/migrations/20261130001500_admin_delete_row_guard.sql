-- Serialize only deletions of actual administrator rows. A statement trigger also ran for
-- zero-row FK cascades and its table-lock upgrade deadlocked concurrent ordinary withdrawals.
-- A private guard row works at READ COMMITTED and forces a serialization failure for a
-- stale REPEATABLE READ snapshot, where an advisory lock alone would not refresh visibility.
create table public.admin_delete_guard (
  id boolean primary key default true check (id),
  revision bigint not null default 0
);
insert into public.admin_delete_guard (id) values (true);
alter table public.admin_delete_guard enable row level security;
revoke all on public.admin_delete_guard from public, anon, authenticated, service_role;
comment on table public.admin_delete_guard is 'Internal serialization row for last-administrator protection; only the trigger owner may write';

create or replace function public.admins_lock_before_delete()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.admin_delete_guard set revision = revision + 1 where id;
  return old;
end $$;
drop trigger admins_last_guard_before on public.admins;
create trigger admins_last_guard_before before delete on public.admins
for each row execute function public.admins_lock_before_delete();
-- Keep the AFTER STATEMENT transition-table guard: a multi-row DELETE cannot remove everyone.

-- All referenced application objects are already schema-qualified. Empty search paths prevent
-- future object shadowing in SECURITY DEFINER helpers and the write-audit trigger.
alter function public.admin_write_audit() set search_path = '';
alter function public.admin_set_feedback_read(bigint, boolean) set search_path = '';
alter function public.admin_add_admin(text) set search_path = '';
alter function public.admin_remove_admin(uuid) set search_path = '';
