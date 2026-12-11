-- MAYAN TECH IA · Esquema Multi-Tenant (Workspaces) · v2.0
-- Soporta los 4 segmentos: institution | independent_teacher | family | individual
-- Ejecutar en el SQL Editor de Supabase DESPUÉS de sqlesquema.sql y access_passes.sql

-- ═══════════ WORKSPACES (contenedor base para los 4 segmentos) ═══════════

create table if not exists public.workspaces (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  type          text not null check (type in ('institution','independent_teacher','family','individual')),
  country       text,
  plan          text not null default 'free' check (plan in ('free','trial','pro','family','campus_starter','campus_pro','custom')),
  trial_ends_at timestamptz,
  billing_email text,
  owner_id      uuid not null references auth.users(id) on delete restrict,
  settings      jsonb not null default '{}'::jsonb,
  created_at    timestamptz not null default now(),
  archived_at   timestamptz
);

create index if not exists idx_workspaces_owner on public.workspaces (owner_id);
create index if not exists idx_workspaces_type  on public.workspaces (type);
create index if not exists idx_workspaces_plan  on public.workspaces (plan);

-- ═══════════ WORKSPACE MEMBERS (roles por tenant) ═══════════

create table if not exists public.workspace_members (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid not null references public.workspaces(id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  role          text not null check (role in ('owner','admin','teacher','student','parent','child')),
  status        text not null default 'active' check (status in ('invited','active','suspended','removed')),
  invited_by    uuid references auth.users(id),
  joined_at     timestamptz,
  created_at    timestamptz not null default now(),
  unique (workspace_id, user_id, role)
);

create index if not exists idx_members_user       on public.workspace_members (user_id);
create index if not exists idx_members_workspace  on public.workspace_members (workspace_id);
create index if not exists idx_members_role       on public.workspace_members (workspace_id, role);

-- ═══════════ GUARDIANS (padre↔hijo, segmento Familia) ═══════════
-- El hijo puede NO tener correo real: se usa child_display_name y PIN

create table if not exists public.guardians (
  id                 uuid primary key default gen_random_uuid(),
  workspace_id       uuid not null references public.workspaces(id) on delete cascade,
  guardian_user_id   uuid not null references auth.users(id) on delete cascade,
  child_user_id      uuid not null references auth.users(id) on delete cascade,
  relation           text not null default 'parent' check (relation in ('parent','tutor_legal','other')),
  child_display_name text,
  child_birthdate    date,
  created_at         timestamptz not null default now(),
  unique (guardian_user_id, child_user_id)
);

create index if not exists idx_guardians_guardian on public.guardians (guardian_user_id);
create index if not exists idx_guardians_child    on public.guardians (child_user_id);

-- Login alterno por PIN para hijos sin correo
create table if not exists public.child_pin_sessions (
  child_user_id uuid primary key references auth.users(id) on delete cascade,
  pin_hash      text not null,
  salt          text not null,
  last_used_at  timestamptz,
  created_at    timestamptz not null default now()
);

-- ═══════════ CLASES / SECCIONES (solo para institution e independent_teacher) ═══════════

create table if not exists public.classes (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name         text not null,
  subject      text,
  grade        text,
  school_year  text,
  invite_code  text unique,
  archived_at  timestamptz,
  created_at   timestamptz not null default now()
);

create index if not exists idx_classes_workspace on public.classes (workspace_id);

create table if not exists public.class_teachers (
  class_id uuid not null references public.classes(id) on delete cascade,
  user_id  uuid not null references auth.users(id) on delete cascade,
  primary key (class_id, user_id)
);

create table if not exists public.enrollments (
  id               uuid primary key default gen_random_uuid(),
  class_id         uuid not null references public.classes(id) on delete cascade,
  student_user_id  uuid not null references auth.users(id) on delete cascade,
  status           text not null default 'active' check (status in ('active','dropped')),
  enrolled_at      timestamptz not null default now(),
  unique (class_id, student_user_id)
);

create index if not exists idx_enrollments_student on public.enrollments (student_user_id);
create index if not exists idx_enrollments_class   on public.enrollments (class_id);

-- ═══════════ CURSOS SUELTOS / TUTORÍAS (segmento Individual) ═══════════

create table if not exists public.course_purchases (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid not null references public.workspaces(id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  course_slug   text not null,
  kind          text not null check (kind in ('thesis','tutoring','course','certification')),
  starts_at     timestamptz not null default now(),
  ends_at       timestamptz,
  status        text not null default 'active' check (status in ('active','expired','refunded')),
  created_at    timestamptz not null default now()
);

create index if not exists idx_purchases_user      on public.course_purchases (user_id);
create index if not exists idx_purchases_workspace on public.course_purchases (workspace_id);

-- ═══════════ STAFF MAYA TIQIA (cross-tenant con auditoría) ═══════════

create table if not exists public.platform_staff (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  scope      text not null default 'read' check (scope in ('read','support','admin')),
  created_at timestamptz not null default now()
);

create table if not exists public.audit_log (
  id            bigint generated always as identity primary key,
  actor_id      uuid references auth.users(id),
  workspace_id  uuid references public.workspaces(id),
  action        text not null,
  target        text,
  metadata      jsonb,
  created_at    timestamptz not null default now()
);

create index if not exists idx_audit_workspace on public.audit_log (workspace_id, created_at desc);
create index if not exists idx_audit_actor     on public.audit_log (actor_id, created_at desc);

-- ═══════════ HELPERS RLS ═══════════

create or replace function public.my_workspace_ids()
returns uuid[]
language sql stable security definer set search_path = pg_catalog, public
as $$
  select coalesce(array_agg(workspace_id), '{}'::uuid[])
  from public.workspace_members
  where user_id = auth.uid() and status = 'active';
$$;

create or replace function public.my_children_ids()
returns uuid[]
language sql stable security definer set search_path = pg_catalog, public
as $$
  select coalesce(array_agg(child_user_id), '{}'::uuid[])
  from public.guardians
  where guardian_user_id = auth.uid();
$$;

create or replace function public.is_platform_staff()
returns boolean
language sql stable security definer set search_path = pg_catalog, public
as $$
  select exists (select 1 from public.platform_staff where user_id = auth.uid());
$$;

create or replace function public.has_role_in_workspace(p_workspace uuid, p_roles text[])
returns boolean
language sql stable security definer set search_path = pg_catalog, public
as $$
  select exists (
    select 1 from public.workspace_members
    where user_id = auth.uid()
      and workspace_id = p_workspace
      and status = 'active'
      and role = any(p_roles)
  );
$$;

grant execute on function public.my_workspace_ids()                       to authenticated;
grant execute on function public.my_children_ids()                        to authenticated;
grant execute on function public.is_platform_staff()                      to authenticated;
grant execute on function public.has_role_in_workspace(uuid, text[])      to authenticated;
