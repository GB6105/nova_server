-- API 역할(anon·authenticated·service_role) 권한 스냅샷. 한 줄에 권한 하나, 컬럼 이름은 row.
-- tests/grants_diff.sh가 로컬과 원격(linked)에서 같은 쿼리를 실행해 비교한다.
-- 읽기 전용 트랜잭션으로 실행하고, 함수·형 이름 표기가 세션 설정에 흔들리지 않도록 search_path를 고정한다
-- (public 객체는 public.으로 표기된다).
begin read only;
set local search_path = pg_catalog;
select row from (
  select 'table ' || r || ' ' || c.relname || ' ' || x as row
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    cross join unnest(array['anon', 'authenticated', 'service_role']) r
    cross join unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN']) x
   where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f') and has_table_privilege(r, c.oid, x)
  union all
  select 'column ' || r.rolname || ' ' || c.relname || '.' || a.attname || ' ' || x.privilege_type
    from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace
    cross join lateral aclexplode(a.attacl) x join pg_roles r on r.oid = x.grantee
   where n.nspname = 'public' and a.attacl is not null and r.rolname in ('anon', 'authenticated', 'service_role')
  union all
  select 'sequence ' || r || ' ' || c.relname || ' ' || x
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    cross join unnest(array['anon', 'authenticated', 'service_role']) r
    cross join unnest(array['USAGE', 'SELECT', 'UPDATE']) x
   where n.nspname = 'public' and c.relkind = 'S' and has_sequence_privilege(r, c.oid, x)
  union all
  select 'function ' || r || ' ' || p.oid::regprocedure::text
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    cross join unnest(array['anon', 'authenticated', 'service_role']) r
   where n.nspname = 'public' and pg_get_userbyid(p.proowner) = 'postgres' and has_function_privilege(r, p.oid, 'execute')
  union all
  -- postgres의 기본 권한: public 스키마 단위와 전역(스키마 없음), PUBLIC(grantee 0) 포함
  select 'default ' || coalesce(n.nspname, '(global)') || ' ' || d.defaclobjtype::text || ' '
         || case when x.grantee = 0 then 'PUBLIC' else pg_get_userbyid(x.grantee) end || ' ' || x.privilege_type
    from pg_default_acl d left join pg_namespace n on n.oid = d.defaclnamespace
    cross join lateral aclexplode(d.defaclacl) x
   where pg_get_userbyid(d.defaclrole) = 'postgres' and (n.nspname = 'public' or d.defaclnamespace = 0)
) t
order by 1;
commit;
