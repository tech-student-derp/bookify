import { useCallback, useEffect, useState } from 'react';

const STORAGE_KEY = 'bookify-dashboard-sidebar-collapsed';

function readCollapsedPreference(): boolean {
  try {
    return window.localStorage.getItem(STORAGE_KEY) === 'true';
  } catch {
    return false;
  }
}

/** Keeps the desktop sidebar preference consistent across all dashboard roles. */
export function useDashboardSidebarPreference() {
  const [collapsed, setCollapsed] = useState(readCollapsedPreference);

  useEffect(() => {
    try {
      window.localStorage.setItem(STORAGE_KEY, String(collapsed));
    } catch {
      // The dashboard still works when browser storage is unavailable.
    }
  }, [collapsed]);

  const toggleCollapsed = useCallback(() => {
    setCollapsed((current) => !current);
  }, []);

  return { collapsed, toggleCollapsed };
}
