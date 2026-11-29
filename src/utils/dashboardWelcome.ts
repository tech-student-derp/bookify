export type DashboardWelcomeRole = 'customer' | 'seller' | 'staff' | 'admin';

export function getLocalTimeGreeting(hour = new Date().getHours()): string {
  if (hour < 12) return 'Good Morning';
  if (hour < 18) return 'Good Afternoon';
  return 'Good Evening';
}

export function getUnreadNotificationLabel(count: number | null): string | null {
  if (count === null || !Number.isInteger(count) || count < 1) return null;
  return `${count} unread notification${count === 1 ? '' : 's'}`;
}

export function usesBackOfficeNotifications(role: DashboardWelcomeRole): boolean {
  return role === 'staff' || role === 'admin';
}
