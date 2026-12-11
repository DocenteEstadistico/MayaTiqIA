-- MAYAN TECH IA · Billing, Trials, Suscripciones y Medición de IA · v2.0
-- Cubre Stripe (card internacional) y pasarelas locales (Mercado Pago, Recurrente, PayPhone).
-- Ejecutar DESPUÉS de workspaces_schema.sql.

-- ═══════════ PLANES (catálogo controlado por MayaTiqIA) ═══════════

create table if not exists public.plans (
  code              text primary key,
  name              text not null,
  segment           text not null check (segment in ('independent_teacher','family','individual','institution')),
  price_cents_usd   int not null default 0,
  billing_period    text not null default 'monthly' check (billing_period in ('monthly','yearly','one_time')),
  max_students      int,
  max_children      int,
  max_teachers      int,
  ai_tokens_monthly int not null default 0,
  features          jsonb not null default '{}'::jsonb,
  active            boolean not null default true,
  created_at        timestamptz not null default now()
);

insert into public.plans (code, name, segment, price_cents_usd, billing_period, max_students, max_children, max_teachers, ai_tokens_monthly, features) values
  ('free_individual',    'Gratis Individual',         'individual',          0,    'monthly', null, null, null,  20000,  '{"pegasus_assistant":true, "exercises_limit_daily":10}'),
  ('pro_teacher',        'Pro Profesor',              'independent_teacher', 1500, 'monthly', 40,   null, 1,     200000, '{"pegasus_assistant":true, "pdf_exports":true, "classes":true}'),
  ('family_basic',       'Familia',                   'family',              900,  'monthly', null, 3,    null,  100000, '{"pegasus_assistant":true, "parent_reports":true}'),
  ('family_plus',        'Familia Plus',              'family',              1500, 'monthly', null, 5,    null,  250000, '{"pegasus_assistant":true, "parent_reports":true, "weekly_email":true}'),
  ('campus_starter',     'Campus Starter',            'institution',         9900, 'monthly', 50,   null, 5,     500000, '{"pegasus_assistant":true, "director_dashboard":true, "pdf_exports":true}'),
  ('campus_pro',         'Campus Pro',                'institution',         29900,'monthly', 300,  null, 30,    2000000,'{"pegasus_assistant":true, "director_dashboard":true, "sso":true, "early_warnings":true, "api_access":true}'),
  ('thesis_tutoring',    'Tutoría Tesis (sesión)',    'individual',          4900, 'one_time',null, null, null,  150000, '{"thesis_tutoring":true, "apa7_generator":true}')
on conflict (code) do nothing;

-- ═══════════ SUSCRIPCIONES (una por workspace) ═══════════

create table if not exists public.subscriptions (
  id                   uuid primary key default gen_random_uuid(),
  workspace_id         uuid not null references public.workspaces(id) on delete cascade,
  plan_code            text not null references public.plans(code),
  status               text not null check (status in ('trialing','active','past_due','canceled','expired')),
  provider             text check (provider in ('stripe','mercado_pago','recurrente','payphone','manual')),
  provider_customer_id text,
  provider_sub_id      text,
  current_period_start timestamptz not null default now(),
  current_period_end   timestamptz not null,
  cancel_at            timestamptz,
  canceled_at          timestamptz,
  created_at           timestamptz not null default now(),
  unique (workspace_id, provider_sub_id)
);

create index if not exists idx_subs_workspace on public.subscriptions (workspace_id, status);
create index if not exists idx_subs_provider  on public.subscriptions (provider, provider_sub_id);

-- ═══════════ PAGOS ═══════════

create table if not exists public.payments (
  id                 uuid primary key default gen_random_uuid(),
  workspace_id       uuid not null references public.workspaces(id) on delete cascade,
  subscription_id    uuid references public.subscriptions(id),
  provider           text not null,
  provider_charge_id text unique,
  amount_cents       int not null,
  currency           text not null default 'USD',
  status             text not null check (status in ('pending','succeeded','failed','refunded')),
  paid_at            timestamptz,
  metadata           jsonb,
  created_at         timestamptz not null default now()
);

create index if not exists idx_payments_workspace on public.payments (workspace_id, created_at desc);

-- ═══════════ CÓDIGOS PROMOCIONALES (≠ access_codes: descuento, no acceso) ═══════════

create table if not exists public.promo_codes (
  code              text primary key,
  description       text,
  discount_percent  int check (discount_percent between 1 and 100),
  trial_extra_days  int default 0,
  max_redemptions   int,
  redeemed_count    int not null default 0,
  valid_until       timestamptz,
  created_by        uuid references auth.users(id),
  created_at        timestamptz not null default now(),
  active            boolean not null default true
);

-- ═══════════ MEDIDOR DE USO DE IA (Pegasus / LLM) ═══════════
-- Se registra un evento por cada llamada; se agrega por mes/workspace.

create table if not exists public.ai_usage_events (
  id            bigint generated always as identity primary key,
  workspace_id  uuid not null references public.workspaces(id) on delete cascade,
  user_id       uuid not null references auth.users(id),
  feature       text not null,
  tokens_in     int not null default 0,
  tokens_out    int not null default 0,
  cost_cents    int not null default 0,
  created_at    timestamptz not null default now()
);

create index if not exists idx_ai_usage_workspace on public.ai_usage_events (workspace_id, created_at desc);

create materialized view if not exists public.ai_usage_monthly as
select
  workspace_id,
  date_trunc('month', created_at)::date as period,
  sum(tokens_in + tokens_out) as total_tokens,
  sum(cost_cents) as total_cost_cents,
  count(*) as calls
from public.ai_usage_events
group by workspace_id, date_trunc('month', created_at);

create index if not exists idx_ai_usage_monthly_pk
  on public.ai_usage_monthly (workspace_id, period);

-- ═══════════ RPC: ¿puedo usar Pegasus este mes? ═══════════

create or replace function public.can_use_pegasus(p_workspace uuid)
returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public
as $$
declare
  v_quota      int;
  v_used       int;
  v_plan       text;
begin
  if auth.uid() is null then
    raise exception 'Debes iniciar sesión.' using errcode = '28000';
  end if;
  if not (p_workspace = any(public.my_workspace_ids()) or public.is_platform_staff()) then
    raise exception 'No autorizado.' using errcode = '42501';
  end if;

  select s.plan_code, p.ai_tokens_monthly
    into v_plan, v_quota
  from public.subscriptions s
  join public.plans p on p.code = s.plan_code
  where s.workspace_id = p_workspace
    and s.status in ('trialing','active')
  order by s.current_period_end desc
  limit 1;

  if v_quota is null then
    v_quota := 0;
  end if;

  select coalesce(sum(tokens_in + tokens_out), 0)
    into v_used
  from public.ai_usage_events
  where workspace_id = p_workspace
    and created_at >= date_trunc('month', now());

  return jsonb_build_object(
    'plan',      coalesce(v_plan, 'none'),
    'quota',     v_quota,
    'used',      v_used,
    'remaining', greatest(v_quota - v_used, 0),
    'allowed',   v_used < v_quota
  );
end;
$$;

revoke all on function public.can_use_pegasus(uuid) from public, anon;
grant execute on function public.can_use_pegasus(uuid) to authenticated;

-- ═══════════ RPC: iniciar un trial self-serve (14 días) ═══════════

create or replace function public.start_workspace_trial(
  p_name text,
  p_type text,
  p_plan_code text
)
returns uuid
language plpgsql security definer set search_path = pg_catalog, public
as $$
declare
  v_workspace uuid;
  v_plan      public.plans%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Debes iniciar sesión.' using errcode = '28000';
  end if;

  select * into v_plan from public.plans where code = p_plan_code and active;
  if not found then
    raise exception 'Plan no válido.' using errcode = '22023';
  end if;

  insert into public.workspaces (name, type, plan, trial_ends_at, owner_id)
  values (p_name, p_type, 'trial', now() + interval '14 days', auth.uid())
  returning id into v_workspace;

  insert into public.workspace_members (workspace_id, user_id, role, status, joined_at)
  values (v_workspace, auth.uid(), 'owner', 'active', now());

  insert into public.subscriptions (
    workspace_id, plan_code, status, provider,
    current_period_start, current_period_end
  ) values (
    v_workspace, p_plan_code, 'trialing', 'manual',
    now(), now() + interval '14 days'
  );

  insert into public.audit_log (actor_id, workspace_id, action, target)
  values (auth.uid(), v_workspace, 'start_trial', p_plan_code);

  return v_workspace;
end;
$$;

revoke all on function public.start_workspace_trial(text, text, text) from public, anon;
grant execute on function public.start_workspace_trial(text, text, text) to authenticated;

-- ═══════════ RLS BILLING ═══════════

alter table public.plans              enable row level security;
alter table public.subscriptions      enable row level security;
alter table public.payments           enable row level security;
alter table public.promo_codes        enable row level security;
alter table public.ai_usage_events    enable row level security;

grant select on public.plans to anon, authenticated;
grant select on public.subscriptions, public.payments, public.ai_usage_events to authenticated;

drop policy if exists plans_public_read on public.plans;
create policy plans_public_read on public.plans for select using (active);

drop policy if exists subs_select_workspace on public.subscriptions;
create policy subs_select_workspace on public.subscriptions for select to authenticated
using (workspace_id = any(public.my_workspace_ids()) or public.is_platform_staff());

drop policy if exists payments_select_workspace on public.payments;
create policy payments_select_workspace on public.payments for select to authenticated
using (
  (workspace_id = any(public.my_workspace_ids())
   and public.has_role_in_workspace(workspace_id, array['owner','admin']))
  or public.is_platform_staff()
);

drop policy if exists ai_usage_select_workspace on public.ai_usage_events;
create policy ai_usage_select_workspace on public.ai_usage_events for select to authenticated
using (
  (workspace_id = any(public.my_workspace_ids())
   and public.has_role_in_workspace(workspace_id, array['owner','admin']))
  or public.is_platform_staff()
);

-- promo_codes: solo staff los crea/lee en crudo; redención va por RPC aparte.
drop policy if exists promos_staff_only on public.promo_codes;
create policy promos_staff_only on public.promo_codes for all to authenticated
using (public.is_platform_staff())
with check (public.is_platform_staff());
