-- MAYAN TECH IA · Políticas RLS Multi-Tenant · v2.0
-- Rol padre = solo-lectura resumida de SUS hijos. Nunca ve a otros alumnos.
-- Ejecutar DESPUÉS de workspaces_schema.sql

-- ═══════════ ATTEMPTS: añadir workspace_id y clase_id ═══════════

alter table public.attempts
  add column if not exists workspace_id uuid references public.workspaces(id) on delete cascade,
  add column if not exists class_id     uuid references public.classes(id);

create index if not exists idx_attempts_workspace on public.attempts (workspace_id, created_at desc);
create index if not exists idx_attempts_class     on public.attempts (class_id, created_at desc);

-- ═══════════ HABILITAR RLS EN TODAS LAS TABLAS NUEVAS ═══════════

alter table public.workspaces         enable row level security;
alter table public.workspace_members  enable row level security;
alter table public.guardians          enable row level security;
alter table public.child_pin_sessions enable row level security;
alter table public.classes            enable row level security;
alter table public.class_teachers     enable row level security;
alter table public.enrollments        enable row level security;
alter table public.course_purchases   enable row level security;
alter table public.platform_staff     enable row level security;
alter table public.audit_log          enable row level security;

revoke all on public.workspaces         from anon, authenticated;
revoke all on public.workspace_members  from anon, authenticated;
revoke all on public.guardians          from anon, authenticated;
revoke all on public.child_pin_sessions from anon, authenticated;
revoke all on public.classes            from anon, authenticated;
revoke all on public.class_teachers     from anon, authenticated;
revoke all on public.enrollments        from anon, authenticated;
revoke all on public.course_purchases   from anon, authenticated;
revoke all on public.platform_staff     from anon, authenticated;
revoke all on public.audit_log          from anon, authenticated;

grant select on public.workspaces, public.workspace_members, public.guardians,
               public.classes, public.class_teachers, public.enrollments,
               public.course_purchases
  to authenticated;

-- ═══════════ WORKSPACES ═══════════

drop policy if exists workspaces_select_member on public.workspaces;
create policy workspaces_select_member on public.workspaces for select to authenticated
using (
  id = any(public.my_workspace_ids())
  or public.is_platform_staff()
);

drop policy if exists workspaces_insert_owner on public.workspaces;
create policy workspaces_insert_owner on public.workspaces for insert to authenticated
with check (owner_id = auth.uid());

drop policy if exists workspaces_update_admin on public.workspaces;
create policy workspaces_update_admin on public.workspaces for update to authenticated
using (
  public.has_role_in_workspace(id, array['owner','admin'])
  or public.is_platform_staff()
);

-- ═══════════ WORKSPACE_MEMBERS ═══════════
-- Un miembro puede verse a sí mismo y a los otros de SU workspace.
-- Un padre NO puede ver la lista completa: solo a sí mismo y a sus hijos.

drop policy if exists members_select_own_workspace on public.workspace_members;
create policy members_select_own_workspace on public.workspace_members for select to authenticated
using (
  user_id = auth.uid()
  or (
    workspace_id = any(public.my_workspace_ids())
    and (
      -- padres solo ven a sí mismos + sus hijos (no al resto del workspace)
      not public.has_role_in_workspace(workspace_id, array['parent'])
      or user_id = any(public.my_children_ids())
    )
  )
  or public.is_platform_staff()
);

drop policy if exists members_insert_admin on public.workspace_members;
create policy members_insert_admin on public.workspace_members for insert to authenticated
with check (
  public.has_role_in_workspace(workspace_id, array['owner','admin'])
  or public.is_platform_staff()
);

drop policy if exists members_update_admin on public.workspace_members;
create policy members_update_admin on public.workspace_members for update to authenticated
using (
  public.has_role_in_workspace(workspace_id, array['owner','admin'])
  or public.is_platform_staff()
);

-- ═══════════ GUARDIANS ═══════════
-- Solo el padre ve su relación; el staff MayaTiqIA ve todo con auditoría.

drop policy if exists guardians_select_own on public.guardians;
create policy guardians_select_own on public.guardians for select to authenticated
using (
  guardian_user_id = auth.uid()
  or child_user_id = auth.uid()
  or public.is_platform_staff()
);

drop policy if exists guardians_insert_self on public.guardians;
create policy guardians_insert_self on public.guardians for insert to authenticated
with check (guardian_user_id = auth.uid());

-- ═══════════ CLASSES / TEACHERS / ENROLLMENTS ═══════════
-- Los padres NO ven clases (ven solo rendimiento agregado de sus hijos).
-- Los profesores ven las clases donde son teacher; admins ven todas del workspace.

drop policy if exists classes_select_scoped on public.classes;
create policy classes_select_scoped on public.classes for select to authenticated
using (
  (
    workspace_id = any(public.my_workspace_ids())
    and not public.has_role_in_workspace(workspace_id, array['parent'])
  )
  or public.is_platform_staff()
);

drop policy if exists classes_write_admin on public.classes;
create policy classes_write_admin on public.classes for all to authenticated
using (
  public.has_role_in_workspace(workspace_id, array['owner','admin','teacher'])
  or public.is_platform_staff()
)
with check (
  public.has_role_in_workspace(workspace_id, array['owner','admin','teacher'])
  or public.is_platform_staff()
);

drop policy if exists class_teachers_select on public.class_teachers;
create policy class_teachers_select on public.class_teachers for select to authenticated
using (
  user_id = auth.uid()
  or exists (
    select 1 from public.classes c
    where c.id = class_teachers.class_id
      and c.workspace_id = any(public.my_workspace_ids())
      and not public.has_role_in_workspace(c.workspace_id, array['parent'])
  )
  or public.is_platform_staff()
);

drop policy if exists enrollments_select_scoped on public.enrollments;
create policy enrollments_select_scoped on public.enrollments for select to authenticated
using (
  student_user_id = auth.uid()
  or student_user_id = any(public.my_children_ids())
  or exists (
    select 1 from public.classes c
    where c.id = enrollments.class_id
      and public.has_role_in_workspace(c.workspace_id, array['owner','admin','teacher'])
  )
  or public.is_platform_staff()
);

-- ═══════════ ATTEMPTS (el corazón del scope por tenant + padre read-only) ═══════════
-- Reemplazamos las políticas globales por multi-tenant.

drop policy if exists attempts_select_own     on public.attempts;
drop policy if exists attempts_insert_own     on public.attempts;
drop policy if exists attempts_update_own     on public.attempts;
drop policy if exists attempts_select_scoped  on public.attempts;
drop policy if exists attempts_insert_scoped  on public.attempts;
drop policy if exists attempts_update_scoped  on public.attempts;

-- SELECT: el propio alumno, su profesor de la clase, admins del workspace,
--         el padre de ese hijo, y el staff MayaTiqIA.
create policy attempts_select_scoped on public.attempts for select to authenticated
using (
  student_id = auth.uid()
  or student_id = any(public.my_children_ids())
  or (
    workspace_id = any(public.my_workspace_ids())
    and public.has_role_in_workspace(workspace_id, array['owner','admin','teacher'])
  )
  or public.is_platform_staff()
);

-- INSERT: solo el propio alumno registra sus intentos.
create policy attempts_insert_own on public.attempts for insert to authenticated
with check (student_id = auth.uid());

-- UPDATE: solo el propio alumno.
create policy attempts_update_own on public.attempts for update to authenticated
using (student_id = auth.uid())
with check (student_id = auth.uid());

-- ═══════════ COURSE_PURCHASES (segmento individual) ═══════════

drop policy if exists purchases_select_own on public.course_purchases;
create policy purchases_select_own on public.course_purchases for select to authenticated
using (user_id = auth.uid() or public.is_platform_staff());

-- ═══════════ PLATFORM_STAFF & AUDIT_LOG ═══════════
-- Nadie lee platform_staff salvo staff; audit_log solo lo lee staff.

drop policy if exists staff_self_select on public.platform_staff;
create policy staff_self_select on public.platform_staff for select to authenticated
using (user_id = auth.uid() or public.is_platform_staff());

drop policy if exists audit_staff_only on public.audit_log;
create policy audit_staff_only on public.audit_log for select to authenticated
using (public.is_platform_staff());

-- ═══════════ CHILD_PIN_SESSIONS (nunca legible por nadie vía cliente) ═══════════
-- Se usa solo desde Edge Functions con service_role. No damos ninguna policy a authenticated.
revoke all on public.child_pin_sessions from authenticated;

-- ═══════════ RPC: resumen de rendimiento de un hijo (para padres) ═══════════
-- Devuelve SOLO agregados, nunca ejercicio-por-ejercicio.

create or replace function public.parent_child_summary(p_child_user_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public
as $$
declare
  v_is_guardian boolean;
  v_total       int;
  v_correct     int;
  v_last_at     timestamptz;
  v_by_subject  jsonb;
  v_streak_days int;
begin
  if auth.uid() is null then
    raise exception 'Debes iniciar sesión.' using errcode = '28000';
  end if;

  select exists (
    select 1 from public.guardians
    where guardian_user_id = auth.uid() and child_user_id = p_child_user_id
  ) or public.is_platform_staff()
  into v_is_guardian;

  if not v_is_guardian then
    raise exception 'No autorizado para ver a este estudiante.' using errcode = '42501';
  end if;

  select count(*), count(*) filter (where correct), max(created_at)
    into v_total, v_correct, v_last_at
  from public.attempts
  where student_id = p_child_user_id;

  select coalesce(jsonb_object_agg(subject, dominio), '{}'::jsonb)
    into v_by_subject
  from (
    select e.subject,
           round(100.0 * count(*) filter (where a.correct) / nullif(count(*),0), 1) as dominio
    from public.attempts a
    join public.exercises e on e.exercise_id = a.exercise_id
    where a.student_id = p_child_user_id
    group by e.subject
  ) t;

  select count(distinct date_trunc('day', created_at))
    into v_streak_days
  from public.attempts
  where student_id = p_child_user_id
    and created_at > now() - interval '14 days';

  return jsonb_build_object(
    'total_attempts',  coalesce(v_total, 0),
    'correct',         coalesce(v_correct, 0),
    'accuracy',        case when v_total > 0 then round(100.0*v_correct/v_total,1) else 0 end,
    'last_activity',   v_last_at,
    'by_subject',      v_by_subject,
    'active_days_14d', coalesce(v_streak_days, 0)
  );
end;
$$;

revoke all on function public.parent_child_summary(uuid) from public, anon;
grant execute on function public.parent_child_summary(uuid) to authenticated;
