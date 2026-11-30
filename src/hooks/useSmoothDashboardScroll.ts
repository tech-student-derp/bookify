import { useEffect, useRef } from 'react';
import Lenis from 'lenis';

const NATIVE_SCROLL_REGIONS = [
  '[data-lenis-prevent]',
  '.customer-dashboard-sidebar',
  '.seller-sidebar',
  '.bo-sidebar',
  '.bo-table-scroll',
  '.bo-modal-backdrop',
  '.bo-drawer-backdrop',
  '[aria-modal="true"]',
  '[role="presentation"]',
  '.bo-activity-feed',
  '.user-notification-list',
].join(', ');

/** Adds eased wheel scrolling and returns dashboard pages to their start on navigation. */
export function useSmoothDashboardScroll(locationKey: string) {
  const lenisRef = useRef<Lenis | null>(null);

  useEffect(() => {
    const lenis = new Lenis({
      autoRaf: true,
      smoothWheel: true,
      syncTouch: false,
      stopInertiaOnNavigate: true,
      respectReducedMotion: true,
      prevent: (node) => node.closest(NATIVE_SCROLL_REGIONS) !== null,
    });
    lenisRef.current = lenis;

    return () => {
      lenis.destroy();
      if (lenisRef.current === lenis) lenisRef.current = null;
    };
  }, []);

  useEffect(() => {
    const lenis = lenisRef.current;
    if (!lenis) return;

    const syncModalScroll = () => {
      if (document.querySelector('[aria-modal="true"]')) lenis.stop();
      else lenis.start();
    };
    const observer = new MutationObserver(syncModalScroll);
    observer.observe(document.body, { childList: true, subtree: true });
    syncModalScroll();

    return () => observer.disconnect();
  }, []);

  useEffect(() => {
    const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (lenisRef.current) lenisRef.current.scrollTo(0, { immediate: reducedMotion });
    else window.scrollTo({ top: 0, behavior: reducedMotion ? 'auto' : 'smooth' });
  }, [locationKey]);
}
