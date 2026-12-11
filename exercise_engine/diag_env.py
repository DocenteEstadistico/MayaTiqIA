#!/usr/bin/env python3
"""Diagnostico seguro del .env - nunca imprime el valor de la password."""
import os
from dotenv import load_dotenv
load_dotenv()

def diag(name):
    v = os.getenv(name) or ''
    status = []
    if not v:
        status.append('VACIA')
    elif v in ('PEGA_AQUI_TU_PASSWORD_NUEVA', 'PEGATU_NUEVA_PASSWORD_AQUI'):
        status.append('SIGUE EL PLACEHOLDER (no editaste la linea)')
    else:
        status.append(f'len={len(v)}')
        if v != v.strip():
            status.append('TIENE ESPACIOS O SALTOS AL INICIO/FINAL')
        if v.startswith("'") or v.startswith('"'):
            status.append('EMPIEZA CON COMILLA (quitala)')
        if v.endswith("'") or v.endswith('"'):
            status.append('TERMINA CON COMILLA (quitala)')
        if '\n' in v or '\r' in v:
            status.append('CONTIENE SALTO DE LINEA')
        s = v.strip()
        if s:
            status.append(f'empieza="{s[0]}" termina="{s[-1]}"')
    print(f'  {name:25s}  {" | ".join(status)}')

print('Diagnostico de variables del .env (no expone contenido):')
print()
diag('SUPABASE_DB_HOST')
diag('SUPABASE_DB_PORT')
diag('SUPABASE_DB_USER')
diag('SUPABASE_DB_NAME')
diag('SUPABASE_DB_PASSWORD')
