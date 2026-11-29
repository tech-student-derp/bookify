import { useEffect, useState, type FC, type ReactNode } from 'react';
import { useAuth } from '../contexts/AuthContext';
import { getNotifications } from '../services/phase4Api';
import { getUserNotifications } from '../services/userNotificationApi';
import type { User } from '../types/auth';
import { getLocalTimeGreeting, getUnreadNotificationLabel, usesBackOfficeNotifications } from '../utils/dashboardWelcome';

const WELCOME_ENTRY_MS = 360;
const REDUCED_WELCOME_ENTRY_MS = 220;
const WELCOME_PAUSE_MS = 850;
const WELCOME_EXIT_MS = 480;
const REDUCED_WELCOME_EXIT_MS = 220;

interface DashboardWelcomeTransitionProps {
  children: ReactNode;
  theme: 'light' | 'dark';
}

const DashboardWelcomeTransition: FC<DashboardWelcomeTransitionProps> = ({ children, theme }) => {
  const { user, authenticated, loading } = useAuth();

  if (loading || !authenticated || !user) return <>{children}</>;

  const name = [user.first_name, user.last_name]
    .map((part) => part.trim())
    .filter(Boolean)
    .join(' ');

  // Wait for the authenticated profile so the welcome never renders an empty or stale name.
  if (!name) return <>{children}</>;

  return <DashboardWelcomeOverlay key={`${user.role}:${user.id}`} user={user} name={name} theme={theme}>{children}</DashboardWelcomeOverlay>;
};

export interface DashboardWelcomeOverlayProps {
  children: ReactNode;
  name: string;
  theme: 'light' | 'dark';
  user: User;
}

export const DashboardWelcomeOverlay: FC<DashboardWelcomeOverlayProps> = ({ children, name, theme, user }) => {
  const [phase, setPhase] = useState<'entering' | 'exiting' | 'done'>('entering');
  const [unreadCount, setUnreadCount] = useState<number | null>(null);
  const isBlocking = phase !== 'done';

  useEffect(() => {
    let alive = true;
    const fetchUnreadCount = usesBackOfficeNotifications(user.role)
      ? getNotifications()
      : getUserNotifications();

    void fetchUnreadCount
      .then((result) => {
        if (alive && Number.isInteger(result.unread_count) && result.unread_count >= 0) {
          setUnreadCount(result.unread_count);
        }
      })
      .catch(() => {
        // An unavailable notification service should not block or invent a count for the greeting.
      });

    return () => { alive = false; };
  }, [user.id, user.role]);

  useEffect(() => {
    let exitTimer = 0;
    const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    const entryDuration = reducedMotion ? REDUCED_WELCOME_ENTRY_MS : WELCOME_ENTRY_MS;
    const displayTimer = window.setTimeout(() => {
      setPhase('exiting');
      exitTimer = window.setTimeout(
        () => setPhase('done'),
        reducedMotion ? REDUCED_WELCOME_EXIT_MS : WELCOME_EXIT_MS,
      );
    }, entryDuration + WELCOME_PAUSE_MS);

    return () => {
      window.clearTimeout(displayTimer);
      window.clearTimeout(exitTimer);
    };
  }, []);

  useEffect(() => {
    if (!isBlocking) return;
    const previousOverflow = document.body.style.overflow;
    const activeElement = document.activeElement;
    if (activeElement instanceof HTMLElement) activeElement.blur();
    document.body.style.overflow = 'hidden';
    return () => { document.body.style.overflow = previousOverflow; };
  }, [isBlocking]);

  const greeting = getLocalTimeGreeting();
  const unreadLabel = getUnreadNotificationLabel(unreadCount);

  return (
    <>
      <div
        className="dashboard-welcome-page"
        inert={isBlocking}
        aria-hidden={isBlocking || undefined}
      >
        {children}
      </div>
      {isBlocking && (
        <section
          className={`dashboard-welcome-overlay${phase === 'exiting' ? ' is-exiting' : ''}`}
          data-theme={theme}
          role="status"
          aria-live="polite"
          aria-atomic="true"
          aria-label={`${greeting}, ${name}`}
        >
          <div className="dashboard-welcome-content">
            <p className="dashboard-welcome-eyebrow"><span /> BOOKIFY / YOUR READING SPACE</p>
            <h1>
              <span>{greeting},</span>
              <strong>{name}!</strong>
            </h1>
            {unreadLabel && (
              <p className="dashboard-welcome-notifications">
                <span aria-hidden="true" />
                {unreadLabel}
              </p>
            )}
          </div>
          <span className="dashboard-welcome-index" aria-hidden="true">A GOOD PLACE TO BEGIN</span>
        </section>
      )}
    </>
  );
};

export default DashboardWelcomeTransition;
