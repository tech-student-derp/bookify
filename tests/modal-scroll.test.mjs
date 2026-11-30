import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

test('modal presence locks the page and contains scrolling for nested dialogs', () => {
  const css = read('src/App.css');
  const lenis = read('src/hooks/useSmoothDashboardScroll.ts');

  assert.match(css, /html:has\(\[aria-modal="true"\]\)[\s\S]*?body:has\(\[aria-modal="true"\]\)\s*\{\s*overflow:\s*hidden/s);
  assert.match(css, /\[aria-modal="true"\][\s\S]*?overscroll-behavior:\s*contain/s);
  assert.match(css, /\[role="presentation"\]:has\(\[aria-modal="true"\]\)/);
  assert.match(lenis, /'\[aria-modal="true"\]'/);
  assert.match(lenis, /'\[role="presentation"\]'/);
  assert.match(lenis, /prevent:\s*\(node\) => node\.closest\(NATIVE_SCROLL_REGIONS\) !== null/);
  assert.match(lenis, /document\.querySelector\('\[aria-modal="true"\]'\)\) lenis\.stop\(\)/);
  assert.match(lenis, /else lenis\.start\(\)/);
  assert.match(lenis, /new MutationObserver\(syncModalScroll\)/);
  assert.doesNotMatch(lenis, /addEventListener\(['"](?:wheel|touchmove)/);
});

test('modal examples keep their own bounded native scroll regions', () => {
  const appCss = read('src/App.css');
  const marketplace = read('src/pages/MarketplacePage.tsx');
  const sellerLocations = read('src/pages/seller/SellerFulfillmentLocationsPage.tsx');
  const sellerListings = read('src/pages/seller/SellerListingsPage.tsx');
  const cropEditor = read('src/components/BannerCropEditor.tsx');
  const cartDrawer = read('src/components/CartDrawer.tsx');

  assert.match(marketplace, /className="filter-dialog" role="dialog" aria-modal="true"/);
  assert.match(appCss, /\.filter-dialog[^\{]*\{[^}]*max-height:[^;]*;[^}]*overflow:\s*auto/s);
  assert.match(sellerLocations, /overflow-y-auto[^\n]*role="presentation"/);
  assert.match(sellerListings, /max-h-\[75vh\][^\n]*overflow-y-auto/);
  assert.match(cropEditor, /max-h-\[95vh\] overflow-y-auto/);
  assert.match(appCss, /\.bo-modal\s*\{[^}]*max-height:\s*90dvh;\s*overflow:\s*auto/s);
  assert.match(appCss, /\.bo-drawer\s*\{[^}]*height:\s*100%;\s*overflow-y:\s*auto/s);
  assert.match(appCss, /\.cart-drawer-body\s*\{[^}]*overflow:\s*auto/s);
  assert.match(cartDrawer, /aria-modal="true"/);
});
