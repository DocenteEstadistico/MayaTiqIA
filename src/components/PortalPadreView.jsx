import React, { useCallback, useEffect, useMemo, useState } from 'react';
import {
  Users, TrendingUp, Calendar, BookOpen, Flame, Shield, AlertCircle,
  ChevronRight, ArrowLeft, Baby, Mail
} from 'lucide-react';
import { toast } from 'sonner';
import { supabase, isSupabaseConfigured } from '../lib/supabaseClient';

/**
 * PortalPadreView — Vista de SOLO LECTURA para el rol `parent`.
 *
 * El padre NO puede:
 *   · Ver estudiantes que no son sus hijos.
 *   · Ver el aula, mapa de calor del grupo ni dashboard institucional.
 *   · Asignar tareas, crear clases ni modificar contenido.
 *
 * Toda la información viene de la RPC `parent_child_summary(child_user_id)`
 * que ya filtra por `guardians.guardian_user_id = auth.uid()` en Postgres.
 */
export default function PortalPadreView({ onVolver }) {
  const [hijos, setHijos] = useState([]);
  const [hijoSeleccionadoId, setHijoSeleccionadoId] = useState(null);
  const [resumen, setResumen] = useState(null);
  const [cargandoHijos, setCargandoHijos] = useState(true);
  const [cargandoResumen, setCargandoResumen] = useState(false);

  const cargarHijos = useCallback(async () => {
    if (!isSupabaseConfigured) {
      setCargandoHijos(false);
      return;
    }
    const { data, error } = await supabase
      .from('guardians')
      .select('child_user_id, child_display_name, child_birthdate, relation');
    if (error) {
      toast.error('No se pudo cargar la lista de tus hijos.');
      setCargandoHijos(false);
      return;
    }
    setHijos(data ?? []);
    if (data?.length && !hijoSeleccionadoId) {
      setHijoSeleccionadoId(data[0].child_user_id);
    }
    setCargandoHijos(false);
  }, [hijoSeleccionadoId]);

  const cargarResumen = useCallback(async (childId) => {
    if (!childId || !isSupabaseConfigured) return;
    setCargandoResumen(true);
    const { data, error } = await supabase.rpc('parent_child_summary', {
      p_child_user_id: childId,
    });
    if (error) {
      toast.error('No se pudo cargar el resumen.');
      setResumen(null);
    } else {
      setResumen(data);
    }
    setCargandoResumen(false);
  }, []);

  useEffect(() => { cargarHijos(); }, [cargarHijos]);
  useEffect(() => { if (hijoSeleccionadoId) cargarResumen(hijoSeleccionadoId); }, [hijoSeleccionadoId, cargarResumen]);

  const hijoActual = useMemo(
    () => hijos.find((h) => h.child_user_id === hijoSeleccionadoId),
    [hijos, hijoSeleccionadoId]
  );

  const porMateria = useMemo(() => {
    if (!resumen?.by_subject) return [];
    return Object.entries(resumen.by_subject).map(([subject, dominio]) => ({
      subject,
      dominio: Number(dominio) || 0,
    }));
  }, [resumen]);

  return (
    <div className="space-y-8 animate-stagger-in pb-12">
      {/* Encabezado */}
      <div className="bg-gradient-to-r from-emerald-950 via-teal-900 to-amber-950 text-white rounded-3xl p-6 md:p-8 shadow-xl relative overflow-hidden">
        <div className="relative z-10 flex flex-col md:flex-row md:items-center justify-between gap-6">
          <div className="space-y-3 max-w-2xl">
            <div className="inline-flex items-center gap-2 px-3 py-1.5 rounded-full bg-amber-500/20 border border-amber-400/30 text-amber-300 text-xs font-bold uppercase tracking-wider backdrop-blur-md">
              <Shield className="w-4 h-4 text-amber-400" />
              Portal del Padre · Solo Lectura
            </div>
            <h1 className="text-3xl md:text-4xl font-black text-amber-300 tracking-tight">
              Rendimiento de tus hijos
            </h1>
            <p className="text-emerald-100 text-sm md:text-base leading-relaxed">
              Resumen general de progreso, racha y materias activas. Esta vista no incluye información de otros estudiantes ni del aula.
            </p>
          </div>

          {onVolver && (
            <button
              onClick={onVolver}
              className="shrink-0 inline-flex items-center gap-2 px-4 py-2.5 rounded-xl bg-emerald-900/70 hover:bg-emerald-800 border border-emerald-500/40 text-emerald-100 text-xs font-bold"
            >
              <ArrowLeft size={14} /> Volver
            </button>
          )}
        </div>
      </div>

      {/* Selector de hijo */}
      <div className="bg-white dark:bg-emerald-950/30 rounded-3xl p-6 border border-emerald-500/20 shadow-lg">
        <div className="flex items-center gap-2 mb-4">
          <Baby className="text-emerald-600" size={20} />
          <h2 className="font-bold text-emerald-800 dark:text-emerald-200">Tus hijos</h2>
        </div>

        {cargandoHijos ? (
          <p className="text-sm text-gray-500">Cargando…</p>
        ) : hijos.length === 0 ? (
          <div className="rounded-2xl bg-amber-50 dark:bg-amber-900/20 border border-amber-300/40 p-4 text-sm text-amber-900 dark:text-amber-200">
            Todavía no has agregado a ningún hijo. Desde tu cuenta puedes invitar a tu hijo o crear un acceso con PIN.
          </div>
        ) : (
          <div className="flex flex-wrap gap-2">
            {hijos.map((h) => {
              const activo = h.child_user_id === hijoSeleccionadoId;
              return (
                <button
                  key={h.child_user_id}
                  onClick={() => setHijoSeleccionadoId(h.child_user_id)}
                  className={`px-4 py-2 rounded-xl text-sm font-bold border transition-all ${
                    activo
                      ? 'bg-emerald-600 text-white border-emerald-600 shadow-md'
                      : 'bg-white dark:bg-emerald-900/40 text-emerald-800 dark:text-emerald-200 border-emerald-500/30 hover:bg-emerald-50 dark:hover:bg-emerald-900'
                  }`}
                >
                  {h.child_display_name || 'Mi hijo/a'}
                </button>
              );
            })}
          </div>
        )}
      </div>

      {/* Resumen del hijo seleccionado */}
      {hijoActual && (
        <>
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
            <MetricCard
              icon={<TrendingUp className="w-6 h-6" />}
              label="Precisión general"
              value={cargandoResumen ? '—' : `${resumen?.accuracy ?? 0}%`}
              sub={`${resumen?.correct ?? 0} de ${resumen?.total_attempts ?? 0} correctos`}
              tone="emerald"
            />
            <MetricCard
              icon={<Flame className="w-6 h-6" />}
              label="Días activos (14d)"
              value={cargandoResumen ? '—' : `${resumen?.active_days_14d ?? 0}`}
              sub="de los últimos 14 días"
              tone="amber"
            />
            <MetricCard
              icon={<BookOpen className="w-6 h-6" />}
              label="Materias activas"
              value={cargandoResumen ? '—' : `${porMateria.length}`}
              sub="con actividad registrada"
              tone="teal"
            />
            <MetricCard
              icon={<Calendar className="w-6 h-6" />}
              label="Última actividad"
              value={formatearFecha(resumen?.last_activity)}
              sub={resumen?.last_activity ? 'Conectado recientemente' : 'Sin registros'}
              tone="stone"
            />
          </div>

          <div className="bg-white dark:bg-emerald-950/30 rounded-3xl p-6 border border-emerald-500/20 shadow-lg space-y-4">
            <div className="flex items-center justify-between border-b border-emerald-500/20 pb-3">
              <h3 className="text-lg font-bold text-emerald-800 dark:text-emerald-300 flex items-center gap-2">
                <BookOpen size={18} /> Dominio por materia
              </h3>
              <span className="text-[10px] uppercase tracking-wider font-bold text-emerald-600 dark:text-emerald-400">
                Resumen agregado
              </span>
            </div>

            {cargandoResumen ? (
              <p className="text-sm text-gray-500">Cargando…</p>
            ) : porMateria.length === 0 ? (
              <p className="text-sm text-gray-500 dark:text-emerald-300/70">
                Aún no hay actividad suficiente para mostrar dominio por materia.
              </p>
            ) : (
              <div className="space-y-3">
                {porMateria.map(({ subject, dominio }) => (
                  <BarraDominio key={subject} subject={subject} dominio={dominio} />
                ))}
              </div>
            )}
          </div>

          <div className="bg-amber-50 dark:bg-amber-900/15 border border-amber-300/40 rounded-3xl p-5 flex items-start gap-3">
            <AlertCircle className="text-amber-600 dark:text-amber-400 shrink-0 mt-0.5" size={20} />
            <div className="text-xs text-amber-900 dark:text-amber-200 space-y-1">
              <p className="font-bold">¿Por qué no veo el detalle ejercicio por ejercicio?</p>
              <p>
                Este portal muestra únicamente el resumen de progreso de tu hijo. El detalle pedagógico pertenece al estudiante y a su profesor; así protegemos su privacidad y evitamos exponer información del aula.
              </p>
            </div>
          </div>
        </>
      )}
    </div>
  );
}

function MetricCard({ icon, label, value, sub, tone = 'emerald' }) {
  const toneMap = {
    emerald: 'text-emerald-600 dark:text-emerald-300 bg-emerald-500/10',
    amber:   'text-amber-600  dark:text-amber-300  bg-amber-500/10',
    teal:    'text-teal-600   dark:text-teal-300   bg-teal-500/10',
    stone:   'text-stone-600  dark:text-stone-300  bg-stone-500/10',
  };
  return (
    <div className="bg-white dark:bg-emerald-950/40 p-5 rounded-2xl border border-emerald-500/20 shadow-sm flex items-center justify-between">
      <div>
        <span className="text-xs font-bold text-gray-500 dark:text-emerald-300 uppercase tracking-wider">{label}</span>
        <h3 className="text-2xl font-extrabold text-emerald-800 dark:text-emerald-200 mt-1">{value}</h3>
        <span className="text-[11px] text-emerald-600 dark:text-emerald-400 font-semibold">{sub}</span>
      </div>
      <div className={`p-3 rounded-xl ${toneMap[tone]}`}>{icon}</div>
    </div>
  );
}

function BarraDominio({ subject, dominio }) {
  const color =
    dominio >= 80 ? 'bg-emerald-500' :
    dominio >= 60 ? 'bg-amber-500' :
                    'bg-red-500';
  const etiqueta =
    dominio >= 80 ? 'Excelente' :
    dominio >= 60 ? 'Atención' :
                    'Requiere apoyo';
  return (
    <div className="space-y-1.5 p-3 rounded-2xl bg-gray-50 dark:bg-emerald-900/30 border border-emerald-500/10">
      <div className="flex justify-between items-center text-xs font-bold">
        <span className="text-gray-800 dark:text-emerald-100 capitalize">{subject}</span>
        <div className="flex items-center gap-2">
          <span className="font-extrabold text-stone-900 dark:text-white">{dominio}% dominio</span>
          <span className={`text-[10px] px-2 py-0.5 rounded-full text-white font-bold ${color}`}>{etiqueta}</span>
        </div>
      </div>
      <div className="w-full bg-gray-200 dark:bg-emerald-950 h-3 rounded-full overflow-hidden p-0.5">
        <div className={`${color} h-full rounded-full transition-all duration-500`} style={{ width: `${Math.min(100, dominio)}%` }} />
      </div>
    </div>
  );
}

function formatearFecha(v) {
  if (!v) return '—';
  try {
    return new Intl.DateTimeFormat('es', { dateStyle: 'medium' }).format(new Date(v));
  } catch {
    return '—';
  }
}
