#!/usr/bin/env python3
"""Local-only integration test. Does not reset the database; removes only its fixtures."""
import os
import subprocess
import time
import uuid

URL = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres'
BASE = ['psql', URL, '-X', '-tAq', '-v', 'ON_ERROR_STOP=1']

def sql(source, check=True):
    return subprocess.run(BASE, input=source, text=True, capture_output=True, check=check)

def start(source, name):
    env = dict(os.environ, PGAPPNAME=name)
    child = subprocess.Popen(BASE, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
    child.stdin.write(source)
    child.stdin.close()
    child.stdin = None
    return child

def sleeping(name):
    for _ in range(100):
        if sql(f"select count(*) from pg_stat_activity where application_name='{name}' and wait_event='PgSleep'").stdout.strip() == '1':
            return
        time.sleep(.02)
    raise AssertionError('concurrent transaction did not reach barrier')

assert sql('select count(*) from public.admins').stdout.strip() == '0', 'Existing administrators: use a separate local test DB.'
ids = [str(uuid.uuid4()) for _ in range(4)]
names = ['검증' + uuid.uuid4().hex[:8] for _ in ids]
children = []
try:
    for user, nickname in zip(ids, names):
        sql(f"insert into auth.users(id) values ('{user}'); insert into public.profiles(id,nickname,age_14_confirmed_at) values ('{user}','{nickname}',now());")
    # A normal member cascade must neither acquire the admin guard nor wait for another cascade.
    first = start(f"begin; delete from auth.users where id='{ids[0]}'; select pg_sleep(2); commit;", 'nova-normal-a'); children.append(first)
    sleeping('nova-normal-a')
    before = time.monotonic()
    sql(f"delete from auth.users where id='{ids[1]}'")
    assert time.monotonic() - before < 1, 'ordinary withdrawals serialized'
    first.communicate(timeout=5); assert first.returncode == 0
    print('ok: concurrent ordinary withdrawals do not block one another')
    for user in ids[2:]: sql(f"insert into public.admins(user_id) values ('{user}')")
    first = start(f"begin; delete from public.admins where user_id='{ids[2]}'; select pg_sleep(1); commit;", 'nova-admin-a'); children.append(first)
    sleeping('nova-admin-a')
    second = sql(f"delete from public.admins where user_id='{ids[3]}'", check=False)
    first.communicate(timeout=5); assert first.returncode == 0
    assert second.returncode != 0 and 'last admin' in second.stderr
    assert sql('select count(*) from public.admins').stdout.strip() == '1'
    print('ok: concurrent admin removals preserve the final administrator')
    sql(f"insert into public.admins(user_id) values ('{ids[2]}')")
    stale = start(f"begin isolation level repeatable read; select count(*) from public.admins; select pg_sleep(1); delete from public.admins where user_id='{ids[3]}'; commit;", 'nova-stale'); children.append(stale)
    sleeping('nova-stale')
    sql(f"delete from public.admins where user_id='{ids[2]}'")
    _, error = stale.communicate(timeout=5)
    assert stale.returncode != 0 and 'could not serialize' in error
    assert sql('select count(*) from public.admins').stdout.strip() == '1'
    print('ok: stale repeatable-read snapshot cannot remove the final administrator')
finally:
    for child in children:
        if child.poll() is None: child.terminate(); child.wait(timeout=5)
    quoted = ','.join("'" + value + "'" for value in ids)
    nicks = ','.join("'" + value + "'" for value in names)
    sql(f"begin; alter table public.admins disable trigger admins_last_guard_after; delete from auth.users where id in ({quoted}); delete from public.reserved_nicknames where nickname in ({nicks}); alter table public.admins enable trigger admins_last_guard_after; commit;")
