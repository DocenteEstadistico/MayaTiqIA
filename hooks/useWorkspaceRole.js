import { useEffect, useState } from 'react';
import { supabase, isSupabaseConfigured } from '../src/lib/supabaseClient';

const ROLE_PRIORITY = {
  owner: 5,
  admin: 4,
  teacher: 3,
  parent: 2,
  student: 1,
  child: 1,
};

const EMPTY = {
  loading: false,
  userId: null,
  workspaceId: null,
  role: null,
  memberships: [],
};

export function useWorkspaceRole() {
  const [state, setState] = useState({ ...EMPTY, loading: true });

  useEffect(() => {
    let active = true;

    async function load() {
      if (!isSupabaseConfigured) {
        if (active) setState({ ...EMPTY });
        return;
      }

      const { data: { user } } = await supabase.auth.getUser();
      if (!user) {
        if (active) setState({ ...EMPTY });
        return;
      }

      const { data, error } = await supabase
        .from('workspace_members')
        .select('workspace_id, role, status, created_at')
        .eq('user_id', user.id)
        .eq('status', 'active')
        .order('created_at', { ascending: true });

      if (!active) return;

      if (error || !data?.length) {
        setState({ ...EMPTY, userId: user.id });
        return;
      }

      const best = [...data].sort(
        (a, b) => (ROLE_PRIORITY[b.role] ?? 0) - (ROLE_PRIORITY[a.role] ?? 0),
      )[0];

      setState({
        loading: false,
        userId: user.id,
        workspaceId: best.workspace_id,
        role: best.role,
        memberships: data,
      });
    }

    load();

    const { data: sub } = supabase.auth.onAuthStateChange(() => {
      load();
    });

    return () => {
      active = false;
      sub?.subscription?.unsubscribe();
    };
  }, []);

  return state;
}
