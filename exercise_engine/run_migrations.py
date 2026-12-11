#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
MAYAN TECH IA · Ejecutor Automatico de Migraciones SQL contra Supabase
======================================================================

Corre los 5 archivos SQL del esquema multi-tenant en el orden correcto,
cada uno dentro de su propia transaccion. Si uno falla, hace rollback
de ese archivo y se detiene sin tocar los siguientes.

Requisitos:
  pip install psycopg2-binary python-dotenv

Configuracion (en exercise_engine/.env):
  SUPABASE_DB_URL=postgresql://postgres.<ref>:<password>@aws-0-us-east-1.pooler.supabase.com:6543/postgres
                  ^-- de Supabase Dashboard > Project Settings > Database > Connection string > Transaction pooler

Uso:
  cd exercise_engine
  python run_migrations.py              # pide confirmacion antes de correr
  python run_migrations.py --yes        # salta la confirmacion (uso en CI)
  python run_migrations.py --only 1,2   # corre solo los archivos 1 y 2
  python run_migrations.py --dry-run    # muestra lo que haria sin ejecutar
"""

import argparse
import os
import sys
import time
from pathlib import Path

try:
    import psycopg2
    from psycopg2 import sql as pgsql
except ImportError:
    print("[ERROR] Falta psycopg2-binary. Ejecuta:")
    print("        pip install psycopg2-binary python-dotenv")
    sys.exit(1)

try:
    from dotenv import load_dotenv
    load_dotenv()
except ImportError:
    pass  # dotenv es opcional si las vars ya estan exportadas

# ---------------------------------------------------------------- Config

SCRIPT_DIR = Path(__file__).resolve().parent

MIGRATIONS = [
    ("1", "workspaces_schema.sql",       "Tablas base multi-tenant (workspaces, members, guardians, classes, platform_staff, audit_log)"),
    ("2", "rls_policies.sql",            "Politicas RLS por tenant + parent_child_summary (padre read-only)"),
    ("3", "billing_schema.sql",          "Planes, suscripciones, medidor de IA Pegasus"),
    ("4", "director_rpcs.sql",           "RPCs del Portal Profesor/Director"),
    ("5", "migration_to_workspaces.sql", "Migrar estudiantes existentes al nuevo esquema (idempotente)"),
]

# ---------------------------------------------------------------- Helpers

def color(txt, code):
    """Imprime con color ANSI si la terminal lo soporta."""
    if os.environ.get("NO_COLOR") or not sys.stdout.isatty():
        return txt
    return f"\033[{code}m{txt}\033[0m"

OK    = lambda s: color(s, "32")
WARN  = lambda s: color(s, "33")
ERR   = lambda s: color(s, "31")
INFO  = lambda s: color(s, "36")
BOLD  = lambda s: color(s, "1")

def mask_db_url(url: str) -> str:
    """Oculta la password para logs."""
    if "@" not in url or ":" not in url:
        return "***"
    scheme, rest = url.split("://", 1)
    creds, host = rest.split("@", 1)
    user = creds.split(":", 1)[0]
    return f"{scheme}://{user}:***@{host}"

def read_sql(path: Path) -> str:
    return path.read_text(encoding="utf-8")

def run_file(conn, path: Path) -> tuple[bool, str]:
    """Ejecuta un archivo SQL en una transaccion unica. Devuelve (exito, mensaje)."""
    sql_text = read_sql(path)
    try:
        with conn:  # commit automatico si no hay excepcion
            with conn.cursor() as cur:
                cur.execute(sql_text)
                # Capturar NOTICES (RAISE NOTICE del script)
                notices = list(conn.notices)
                conn.notices.clear()
                return True, "\n".join(notices).strip()
    except psycopg2.Error as e:
        # psycopg2 ya hizo rollback al salir del `with conn`
        details = []
        if e.diag.message_primary:  details.append(f"  mensaje: {e.diag.message_primary}")
        if e.diag.message_detail:   details.append(f"  detalle: {e.diag.message_detail}")
        if e.diag.message_hint:     details.append(f"  pista:   {e.diag.message_hint}")
        if e.diag.statement_position: details.append(f"  posicion en SQL: {e.diag.statement_position}")
        if e.diag.context:          details.append(f"  contexto: {e.diag.context.strip()}")
        return False, "\n".join(details) or str(e)

# ---------------------------------------------------------------- Main

def main():
    parser = argparse.ArgumentParser(description="Ejecuta migraciones SQL contra Supabase")
    parser.add_argument("--yes", action="store_true", help="Salta la confirmacion interactiva")
    parser.add_argument("--only", help="Lista de numeros separados por coma, ej: 1,2,3")
    parser.add_argument("--dry-run", action="store_true", help="Solo muestra el plan")
    args = parser.parse_args()

    # Prioridad 1: variables separadas (evita problemas de URL-encoding en la password)
    db_host     = os.getenv("SUPABASE_DB_HOST")
    db_port     = os.getenv("SUPABASE_DB_PORT", "6543")
    db_user     = os.getenv("SUPABASE_DB_USER")
    db_password = os.getenv("SUPABASE_DB_PASSWORD")
    db_name     = os.getenv("SUPABASE_DB_NAME", "postgres")
    conn_kwargs = None
    if db_host and db_user and db_password:
        conn_kwargs = {
            "host": db_host, "port": int(db_port), "user": db_user,
            "password": db_password, "dbname": db_name, "sslmode": "require",
        }
        db_url = f"postgresql://{db_user}:***@{db_host}:{db_port}/{db_name}"
    else:
        # Prioridad 2: URL completa (requiere URL-encoding si la password tiene @, :, /, #, %, +, &, ?, espacio, etc.)
        db_url = os.getenv("SUPABASE_DB_URL")
        if not db_url:
            print(ERR("[ERROR] Falta configuracion de Supabase en el .env de exercise_engine/"))
            print()
            print("Opcion 1 (recomendada, sin URL-encoding): pon estas 4 variables")
            print("  SUPABASE_DB_HOST=aws-0-us-east-2.pooler.supabase.com")
            print("  SUPABASE_DB_PORT=6543")
            print("  SUPABASE_DB_USER=postgres.cyoonbfnvgfntcpcznji")
            print("  SUPABASE_DB_PASSWORD=tu_password_tal_cual")
            print()
            print("Opcion 2: una sola URL (password con caracteres especiales escapados)")
            print("  SUPABASE_DB_URL=postgresql://postgres.<ref>:<password>@<host>:<port>/postgres")
            sys.exit(2)

    # Filtrar que archivos correr
    seleccion = MIGRATIONS
    if args.only:
        nums = {n.strip() for n in args.only.split(",")}
        seleccion = [m for m in MIGRATIONS if m[0] in nums]
        if not seleccion:
            print(ERR(f"[ERROR] Ninguna migracion coincide con --only {args.only}"))
            sys.exit(2)

    # Verificar que todos los archivos existen
    faltantes = [name for _, name, _ in seleccion if not (SCRIPT_DIR / name).exists()]
    if faltantes:
        print(ERR(f"[ERROR] Faltan archivos: {faltantes}"))
        sys.exit(2)

    # Mostrar plan
    print(BOLD("=" * 72))
    print(BOLD("  MAYAN TECH IA - Migraciones SQL contra Supabase"))
    print(BOLD("=" * 72))
    print(f"  Destino: {INFO(mask_db_url(db_url))}")
    print(f"  Archivos a ejecutar: {len(seleccion)}")
    print()
    for num, name, desc in seleccion:
        tam = (SCRIPT_DIR / name).stat().st_size
        print(f"  {BOLD(num)}. {name}  ({tam:,} bytes)")
        print(f"     {desc}")
    print()

    if args.dry_run:
        print(WARN("[DRY-RUN] No se ejecuto nada."))
        return

    if not args.yes:
        print(WARN("[AVISO] Esto modificara tu base de datos de produccion."))
        print(WARN("        Los archivos son idempotentes (seguros de re-ejecutar),"))
        print(WARN("        pero verifica que SUPABASE_DB_URL apunta al proyecto correcto."))
        resp = input("\nEscribe 'SI' para continuar: ").strip()
        if resp != "SI":
            print("Cancelado.")
            return

    # Conectar
    print()
    print(f"{INFO('[CONECTANDO]')} {mask_db_url(db_url)}")
    try:
        if conn_kwargs:
            conn = psycopg2.connect(connect_timeout=15, **conn_kwargs)
        else:
            conn = psycopg2.connect(db_url, connect_timeout=15)
        conn.autocommit = False
    except psycopg2.Error as e:
        print(ERR(f"[ERROR DE CONEXION] {e}"))
        print()
        print("Cosas que revisar:")
        print("  - La password en SUPABASE_DB_URL esta correcta")
        print("  - Usaste el pooler (puerto 6543), no la conexion directa (5432),")
        print("    salvo que tu IP este en la allowlist de Supabase")
        print("  - Tu conexion a internet no bloquea el puerto")
        sys.exit(3)

    # Probar conexion
    with conn.cursor() as cur:
        cur.execute("select current_database(), current_user, version();")
        db, user, ver = cur.fetchone()
    print(f"{OK('[CONECTADO]')} db={db}  user={user}")
    print(f"              {ver.split(',')[0]}")
    print()

    # Ejecutar en orden
    exitos = 0
    total_t0 = time.time()
    for num, name, desc in seleccion:
        path = SCRIPT_DIR / name
        print(BOLD(f"[{num}/{len(seleccion)}] {name}"))
        print(f"       {desc}")
        t0 = time.time()
        ok, msg = run_file(conn, path)
        dt = time.time() - t0
        if ok:
            exitos += 1
            print(f"       {OK('OK')} ({dt:.2f}s)")
            if msg:
                for line in msg.splitlines()[:10]:
                    print(f"       {INFO('notice')} {line}")
        else:
            print(f"       {ERR('FALLO')} ({dt:.2f}s)")
            for line in msg.splitlines():
                print(f"       {ERR('|')} {line}")
            print()
            print(ERR(f"[ABORTADO] Se detuvo en {name}. Las migraciones anteriores SI se aplicaron."))
            print(ERR(f"           Ejecuciones exitosas: {exitos}/{len(seleccion)}"))
            conn.close()
            sys.exit(1)
        print()

    conn.close()
    total_dt = time.time() - total_t0
    print(BOLD("=" * 72))
    print(OK(f"  [EXITO] {exitos}/{len(seleccion)} migraciones aplicadas en {total_dt:.2f}s"))
    print(BOLD("=" * 72))

    # Siguiente paso
    print()
    print("Siguiente paso recomendado:")
    print("  Date de alta como platform_staff para probar el Portal Director.")
    print("  Abre Supabase SQL Editor y ejecuta (cambia el email):")
    print()
    print(INFO("  insert into public.platform_staff (user_id, scope)"))
    print(INFO("  select id, 'admin' from auth.users"))
    print(INFO("  where lower(email) = lower('tu-correo@ejemplo.com')"))
    print(INFO("  on conflict (user_id) do nothing;"))

if __name__ == "__main__":
    main()
