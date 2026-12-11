-- MAYAN TECH IA · RPCs para el Portal Profesor / Director · v2.0
-- Todas las funciones verifican rol a través de has_role_in_workspace.
-- Ejecutar DESPUÉS de rls_policies.sql.

-- ═══════════ 1) MAPA DE CALOR DE DOMINIO POR TEMA (profesor) ═══════════

create or replace function public.class_topic_heatmap(p_class_id uuid)
returns table (
  topic text,
  dominio numeric,
  estado text,
  total int,
  correct int
)
language plpgsql stable security definer set search_path = pg_catalog, public
as $$
declare
  v_workspace uuid;
begin
  select workspace_id into v_workspace from public.classes where id = p_class_id;
  if v_workspace is null then
    raise exception 'Clase no encontrada.' using errcode = '42704';
  end if;
  if not (
    public.has_role_in_workspace(v_workspace, array['owner','admin','teacher'])
    or public.is_platform_staff()
  ) then
    raise exception 'No autorizado.' using errcode = '42501';
  end if;

  return query
  select
    e.topic,
    round(100.0 * count(*) filter (where a.correct) / nullif(count(*),0), 1) as dominio,
    case
      when round(100.0 * count(*) filter (where a.correct) / nullif(count(*),0), 1) >= 80 then 'excelente'
      when round(100.0 * count(*) filter (where a.correct) / nullif(count(*),0), 1) >= 60 then 'atencion'
      else 'critico'
    end as estado,
    count(*)::int                       as total,
    count(*) filter (where a.correct)::int as correct
  from public.attempts a
  join public.exercises e on e.exercise_id = a.exercise_id
  join public.enrollments en on en.student_user_id = a.student_id and en.class_id = p_class_id
  where a.class_id = p_class_id
     or (a.class_id is null and en.status = 'active')
  group by e.topic
  having count(*) > 0
  order by dominio asc nulls last;
end;
$$;

-- ═══════════ 2) MÉTRICAS DE AULA (profesor) ═══════════

create or replace function public.class_metrics(p_class_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public
as $$
declare
  v_workspace uuid;
  v_total_students int;
  v_active_7d int;
  v_promedio numeric;
  v_tema_critico text;
begin
  select workspace_id into v_workspace from public.classes where id = p_class_id;
  if v_workspace is null then
    raise exception 'Clase no encontrada.' using errcode = '42704';
  end if;
  if not (
    public.has_role_in_workspace(v_workspace, array['owner','admin','teacher'])
    or public.is_platform_staff()
  ) then
    raise exception 'No autorizado.' using errcode = '42501';
  end if;

  select count(*) into v_total_students
  from public.enrollments where class_id = p_class_id and status = 'active';

  select count(distinct a.student_id) into v_active_7d
  from public.attempts a
  join public.enrollments en on en.student_user_id = a.student_id and en.class_id = p_class_id
  where a.created_at > now() - interval '7 days';

  select round(100.0 * count(*) filter (where a.correct) / nullif(count(*),0), 1)
    into v_promedio
  from public.attempts a
  join public.enrollments en on en.student_user_id = a.student_id and en.class_id = p_class_id;

  select e.topic into v_tema_critico
  from public.attempts a
  join public.exercises e on e.exercise_id = a.exercise_id
  join public.enrollments en on en.student_user_id = a.student_id and en.class_id = p_class_id
  group by e.topic
  having count(*) >= 5
  order by (count(*) filter (where a.correct)::numeric / count(*)) asc
  limit 1;

  return jsonb_build_object(
    'students_total',  coalesce(v_total_students, 0),
    'students_active', coalesce(v_active_7d, 0),
    'promedio',        coalesce(v_promedio, 0),
    'tema_critico',    v_tema_critico
  );
end;
$$;

-- ═══════════ 3) ALERTAS TEMPRANAS (director) ═══════════
-- Estudiantes con bajo rendimiento o sin actividad en los últimos 7 días.

create or replace function public.early_warnings(p_workspace_id uuid)
returns table (
  student_id uuid,
  display_name text,
  class_name text,
  racha_dias int,
  accuracy numeric,
  riesgo text
)
language plpgsql stable security definer set search_path = pg_catalog, public
as $$
begin
  if not (
    public.has_role_in_workspace(p_workspace_id, array['owner','admin'])
    or public.is_platform_staff()
  ) then
    raise exception 'No autorizado.' using errcode = '42501';
  end if;

  return query
  with attempts_scope as (
    select a.*
    from public.attempts a
    where a.workspace_id = p_workspace_id
  ),
  por_alumno as (
    select
      en.student_user_id,
      c.name as class_name,
      count(distinct date_trunc('day', a.created_at)) filter (where a.created_at > now() - interval '7 days') as dias_activos,
      round(100.0 * count(a.id) filter (where a.correct) / nullif(count(a.id),0), 1) as accuracy
    from public.enrollments en
    join public.classes c on c.id = en.class_id and c.workspace_id = p_workspace_id
    left join attempts_scope a on a.student_id = en.student_user_id
    where en.status = 'active'
    group by en.student_user_id, c.name
  )
  select
    pa.student_user_id,
    coalesce(u.email, 'Estudiante') as display_name,
    pa.class_name,
    coalesce(pa.dias_activos, 0)::int as racha_dias,
    coalesce(pa.accuracy, 0) as accuracy,
    case
      when coalesce(pa.accuracy, 0) < 60 and coalesce(pa.dias_activos, 0) <= 1 then 'Alto'
      when coalesce(pa.accuracy, 0) < 70 or coalesce(pa.dias_activos, 0) <= 2 then 'Medio'
      else 'Bajo'
    end as riesgo
  from por_alumno pa
  join auth.users u on u.id = pa.student_user_id
  where coalesce(pa.accuracy, 0) < 70 or coalesce(pa.dias_activos, 0) <= 2
  order by
    (case when coalesce(pa.accuracy, 0) < 60 and coalesce(pa.dias_activos, 0) <= 1 then 0
          when coalesce(pa.accuracy, 0) < 70 or coalesce(pa.dias_activos, 0) <= 2 then 1
          else 2 end),
    pa.accuracy asc nulls last;
end;
$$;

-- ═══════════ 4) MÉTRICAS INSTITUCIONALES (director) ═══════════

create or replace function public.institution_metrics(p_workspace_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public
as $$
declare
  v_total int;
  v_activos int;
  v_promedio numeric;
begin
  if not (
    public.has_role_in_workspace(p_workspace_id, array['owner','admin'])
    or public.is_platform_staff()
  ) then
    raise exception 'No autorizado.' using errcode = '42501';
  end if;

  select count(distinct en.student_user_id) into v_total
  from public.enrollments en
  join public.classes c on c.id = en.class_id and c.workspace_id = p_workspace_id
  where en.status = 'active';

  select count(distinct a.student_id) into v_activos
  from public.attempts a
  where a.workspace_id = p_workspace_id
    and a.created_at > now() - interval '7 days';

  select round(100.0 * count(*) filter (where correct) / nullif(count(*),0), 1)
    into v_promedio
  from public.attempts
  where workspace_id = p_workspace_id;

  return jsonb_build_object(
    'students_total',    coalesce(v_total, 0),
    'active_7d',         coalesce(v_activos, 0),
    'avg_accuracy',      coalesce(v_promedio, 0),
    'retention_7d_pct',  case when v_total > 0 then round(100.0 * v_activos / v_total, 1) else 0 end
  );
end;
$$;

-- ═══════════ PERMISOS ═══════════

revoke all on function public.class_topic_heatmap(uuid)   from public, anon;
revoke all on function public.class_metrics(uuid)         from public, anon;
revoke all on function public.early_warnings(uuid)        from public, anon;
revoke all on function public.institution_metrics(uuid)   from public, anon;

grant execute on function public.class_topic_heatmap(uuid) to authenticated;
grant execute on function public.class_metrics(uuid)       to authenticated;
grant execute on function public.early_warnings(uuid)      to authenticated;
grant execute on function public.institution_metrics(uuid) to authenticated;
