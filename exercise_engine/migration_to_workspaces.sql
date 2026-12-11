-- MAYAN TECH IA · Migración segura desde el esquema v1.1 hacia v2.0 multi-tenant
-- Mueve a cada usuario activo a un workspace tipo 'individual' sin romper access_grants ni attempts.
-- Idempotente: se puede volver a correr sin duplicar datos.
--
-- Pre-requisito: haber ejecutado workspaces_schema.sql, rls_policies.sql y billing_schema.sql.

begin;

-- 1) Crear un workspace 'individual' por cada estudiante actual que no tenga uno
insert into public.workspaces (id, name, type, plan, owner_id, created_at)
select
  gen_random_uuid(),
  coalesce(nullif(u.email, ''), 'Workspace ' || substr(s.id::text, 1, 8)),
  'individual',
  'free',
  s.id,
  coalesce(s.created_at, now())
from public.students s
join auth.users u on u.id = s.id
where not exists (
  select 1 from public.workspaces w where w.owner_id = s.id and w.type = 'individual'
);

-- 2) Insertar al owner como member active
insert into public.workspace_members (workspace_id, user_id, role, status, joined_at)
select w.id, w.owner_id, 'owner', 'active', w.created_at
from public.workspaces w
where w.type = 'individual'
  and not exists (
    select 1 from public.workspace_members m
    where m.workspace_id = w.id and m.user_id = w.owner_id and m.role = 'owner'
  );

-- 3) Backfill de workspace_id en attempts (para RLS multi-tenant)
update public.attempts a
set workspace_id = w.id
from public.workspaces w
where a.workspace_id is null
  and w.owner_id = a.student_id
  and w.type = 'individual';

-- 4) Vincular access_grants existentes al workspace del usuario (sin romper historial)
-- Añadimos la columna si falta
alter table public.access_grants
  add column if not exists workspace_id uuid references public.workspaces(id) on delete cascade;

update public.access_grants g
set workspace_id = w.id
from public.workspaces w
where g.workspace_id is null
  and w.owner_id = g.user_id
  and w.type = 'individual';

-- 5) Mapear el profile legacy ('bachillerato','universitario',...) a un plan por defecto
-- Esto es puramente informativo; el acceso real lo seguirá determinando access_grants/subscriptions.
update public.workspaces w
set settings = jsonb_set(coalesce(settings, '{}'::jsonb), '{legacy_profile}', to_jsonb(s.profile))
from public.students s
where w.owner_id = s.id
  and w.type = 'individual'
  and (w.settings->>'legacy_profile') is distinct from s.profile;

-- 6) Reemplazar la policy de attempts legacy si aún existe (defensivo)
drop policy if exists attempts_select_own on public.attempts;
drop policy if exists attempts_insert_own on public.attempts;
drop policy if exists attempts_update_own on public.attempts;

-- La política multi-tenant la recrea rls_policies.sql; aseguramos que esté presente.
do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'attempts'
      and policyname = 'attempts_select_scoped'
  ) then
    raise notice 'Falta attempts_select_scoped. Re-ejecutar rls_policies.sql.';
  end if;
end$$;

-- 7) Verificación final: ningún attempt sin workspace_id
do $$
declare v_orphans int;
begin
  select count(*) into v_orphans from public.attempts where workspace_id is null;
  if v_orphans > 0 then
    raise warning 'Quedan % attempts sin workspace_id. Revisar estudiantes huérfanos.', v_orphans;
  end if;
end$$;

commit;

-- ═══════════ ROLLBACK DE EMERGENCIA (correr manualmente si algo salió mal) ═══════════
--
-- begin;
--   update public.attempts set workspace_id = null;
--   update public.access_grants set workspace_id = null;
--   delete from public.workspace_members where role = 'owner';
--   delete from public.workspaces where type = 'individual';
-- commit;
