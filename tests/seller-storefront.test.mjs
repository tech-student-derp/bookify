import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const source = readFileSync(new URL('../backend/controllers/SellerStorefrontController.php', import.meta.url), 'utf8');

test('public storefront loads private listing image key helpers before building cover URLs', () => {
  assert.match(source, /require_once __DIR__ \. '\/\.\.\/utils\/private_listing_files\.php'/);
  assert.match(source, /listingImageUrl\(\$book\['id'\], \$book\['cover_image_path'\]\)/);
});

test('public storefront limits the seller and listings to active approved public records', () => {
  assert.match(source, /sa\.status = 'approved'/);
  assert.match(source, /u\.role = 'seller' AND u\.account_status = 'active'/);
  assert.match(source, /u\.is_verified = 1/);
  assert.match(source, /publicListingVisibilitySql\('b'\)/);
});

test('public profile never serializes the private avatar storage key', () => {
  assert.match(source, /\$profile\['avatar_url'\] =/);
  assert.match(source, /unset\(\$profile\['avatar_key'\], \$profile\['first_name'\], \$profile\['last_name'\]\)/);
});
