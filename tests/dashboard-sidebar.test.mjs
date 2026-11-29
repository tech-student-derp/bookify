import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

test('all dashboard roles use one persisted sidebar preference', () => {
  const hook = read('src/hooks/useDashboardSidebarPreference.ts');
  assert.match(hook, /bookify-dashboard-sidebar-collapsed/);
  assert.match(hook, /localStorage\.getItem\(STORAGE_KEY\)/);
  assert.match(hook, /localStorage\.setItem\(STORAGE_KEY, String\(collapsed\)\)/);
  for (const path of [
    'src/pages/dashboard/DashboardPage.tsx',
    'src/pages/seller/SellerLayout.tsx',
    'src/pages/backoffice/BackOfficePage.tsx',
  ]) {
    assert.match(read(path), /useDashboardSidebarPreference/);
    assert.match(read(path), /data-sidebar-collapsed=\{sidebarCollapsed\}/);
  }
});

test('sidebar branding toggles on desktop and nav labels have accessible names', () => {
  const customer = read('src/pages/dashboard/DashboardSidebar.tsx');
  const seller = read('src/pages/seller/SellerSidebar.tsx');
  const backoffice = read('src/pages/backoffice/BackOfficePage.tsx');
  for (const source of [customer, seller, backoffice]) {
    assert.match(source, /toggleSidebarCollapsed\(\)|onToggleCollapsed\(\)/);
    assert.match(source, /aria-expanded=/);
    assert.match(source, /title=\{item\.(label|path)/);
  }
});

test('sidebar resizing respects reduced-motion preferences and has mobile width overrides', () => {
  const css = read('src/App.css');
  assert.match(css, /prefers-reduced-motion: reduce/);
  assert.match(css, /width \.32s cubic-bezier\(\.22, 1, \.36, 1\)/);
  assert.match(css, /@media \(max-width: 1023px\)/);
  assert.match(css, /\.customer-dashboard-main \{ margin-left: 0;/);
});

test('dashboard scrolling eases wheel input while preserving native touch and nested scrolling', () => {
  const hook = read('src/hooks/useSmoothDashboardScroll.ts');
  const entry = read('src/main.tsx');
  assert.match(hook, /new Lenis\(/);
  assert.match(hook, /smoothWheel: true/);
  assert.match(hook, /syncTouch: false/);
  assert.match(hook, /respectReducedMotion: true/);
  assert.match(hook, /\.bo-table-scroll/);
  assert.match(hook, /scrollTo\(0, \{ immediate: reducedMotion \}\)/);
  assert.match(entry, /lenis\/dist\/lenis\.css/);
});

test('back-office surfaces use the shared theme tokens and provide the shared theme toggle', () => {
  const page = read('src/pages/backoffice/BackOfficePage.tsx');
  const css = read('src/App.css');
  assert.match(page, /<ThemeToggle resolvedScheme=\{resolvedScheme\}/);
  assert.match(css, /\.bo-topbar, \.bo-stat-card, \.bo-panel/);
  assert.match(css, /background: var\(--bo-surface\)/);
  assert.match(css, /var\(--text-heading\)/);
});

test('dashboard header begins at the viewport top across all shared shells', () => {
  const css = read('src/App.css');
  const buyerHeader = read('src/pages/dashboard/DashboardHeader.tsx');
  const sellerHeader = read('src/pages/seller/SellerHeader.tsx');
  assert.doesNotMatch(css, /\.customer-dashboard-main\s*\{\s*padding-top:\s*34px/);
  assert.match(buyerHeader, /position: 'sticky',[\s\S]*?top: 0/);
  assert.match(sellerHeader, /sticky top-0/);
  assert.match(css, /\.bo-topbar \{ position: sticky; top: 0/);
  assert.match(css, /\.customer-dashboard-main \{ min-width: 0; margin-left: var\(--dashboard-sidebar-width\)/);
  assert.match(css, /\.seller-dashboard-main \{ min-width: 0; padding-left: var\(--dashboard-sidebar-width\)/);
});

test('seller application is absent from sidebar navigation and remains public', () => {
  const sidebar = read('src/pages/dashboard/DashboardSidebar.tsx');
  const hero = read('src/components/HeroSection.tsx');
  const footer = read('src/components/Footer.tsx');
  assert.doesNotMatch(sidebar, /seller-application|Apply as Seller/);
  assert.match(hero, /to="\/seller-application"/);
  assert.match(footer, /href: '\/seller-application'/);
});

test('dashboard sidebars omit the extra X and keep mobile navigation close paths', () => {
  const buyerSidebar = read('src/pages/dashboard/DashboardSidebar.tsx');
  const sellerSidebar = read('src/pages/seller/SellerSidebar.tsx');
  const buyerHeader = read('src/pages/dashboard/DashboardHeader.tsx');
  const sellerHeader = read('src/pages/seller/SellerHeader.tsx');
  const backoffice = read('src/pages/backoffice/BackOfficePage.tsx');
  const navbar = read('src/components/Navbar.tsx');
  const app = read('src/App.tsx');
  for (const source of [buyerSidebar, sellerSidebar]) {
    assert.doesNotMatch(source, /x1="18" y1="6" x2="6" y2="18"/);
    assert.match(source, /onClick=\{onClose\}[\s\S]*?className="lg:hidden"/); // mobile backdrop remains
    assert.match(source, /if \(window\.matchMedia\('\(min-width: 1024px\)'\)\.matches\) onToggleCollapsed\(\);\s*else onClose\(\);/);
  }
  assert.match(buyerHeader, /onClick=\{onOpenSidebar\}[\s\S]*?aria-label="Open sidebar"/);
  assert.match(sellerHeader, /onClick=\{onOpenSidebar\}[\s\S]*?aria-label="Open seller navigation"/);
  assert.match(backoffice, /className="bo-mobile-scrim" aria-label="Close navigation" onClick=\{\(\) => setSidebarOpen\(false\)\}/);
  assert.match(navbar, /onClick=\{\(\) => setIsMenuOpen\(\(open\) => !open\)\}/);
  assert.match(app, /!isDashboardRoute && !isBackOfficeRoute && !isSellerRoute && \([\s\S]*?<Navbar/);
});
