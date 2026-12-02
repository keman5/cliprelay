import { useEffect, useRef, useState } from 'react';
import type { AuthMode, AuthRequest, SessionData, UserAccount, WorkspaceRevision, WorkspaceUpdate } from '../../shared/clipnote';
import { api } from './api';

export function useWorkspace() {
  const [session, setSession] = useState<SessionData | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [networkError, setNetworkError] = useState<string | null>(null);
  const busy = useRef(false);

  useEffect(() => {
    let active = true;
    api<SessionData | null>('/session').then((data) => {
      if (active) setSession(data);
    }).catch((error) => {
      if (active) setNetworkError(error.message);
    }).finally(() => {
      if (active) setLoading(false);
    });
    return () => { active = false; };
  }, []);

  async function authenticate(mode: AuthMode, username: string, password: string, remember: boolean) {
    if (busy.current || loading) return { ok: false, error: '正在连接，请稍后再试' };
    busy.current = true;
    try {
      const data = await api<SessionData>('/' + mode, {
        method: 'POST', body: JSON.stringify({ username, password, remember } satisfies AuthRequest),
      });
      setSession(data);
      setNetworkError(null);
      return { ok: true };
    } catch (error) {
      return { ok: false, error: error instanceof Error ? error.message : '连接失败' };
    } finally {
      busy.current = false;
    }
  }

  async function logout() {
    if (busy.current) return false;
    busy.current = true;
    try {
      await api('/logout', { method: 'POST' });
      setSession(null);
      return true;
    } catch (error) {
      setNetworkError(error instanceof Error ? error.message : '退出失败');
      return false;
    } finally {
      busy.current = false;
    }
  }

  async function editAccount<T>(edit: (draft: UserAccount) => T, shouldSave: (result: T) => boolean = () => true) {
    if (!session) return null;
    const account = structuredClone(session.account);
    const result = edit(account);
    if (!shouldSave(result)) return { result, saved: false };
    if (busy.current) {
      setNetworkError('正在保存，请稍后再试');
      return { result, saved: false };
    }
    busy.current = true;
    setSaving(true);
    try {
      const update = { ...account, revision: session.revision } satisfies WorkspaceUpdate;
      const { revision } = await api<WorkspaceRevision>('/workspace', {
        method: 'PUT', body: JSON.stringify(update),
      });
      setSession({ ...session, account, revision });
      setNetworkError(null);
      return { result, saved: true };
    } catch (error) {
      setNetworkError(error instanceof Error ? error.message : '保存失败，请重试');
      return { result, saved: false };
    } finally {
      busy.current = false;
      setSaving(false);
    }
  }

  return { session, loading, saving, networkError, authenticate, logout, editAccount };
}
