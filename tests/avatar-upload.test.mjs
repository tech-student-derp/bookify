import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { requirePersistedAvatarResponse } from '../src/utils/avatarUploadContract.ts';

test('upload success requires a server-confirmed avatar URL', () => {
  const response = { success: true, message: 'Profile picture updated.', avatar_url: '/backend/controllers/AuthController.php?action=avatar-image&v=test' };
  assert.equal(requirePersistedAvatarResponse(response), response);
});

test('upload rejects false success responses without a persisted avatar URL', () => {
  assert.throws(() => requirePersistedAvatarResponse({ success: true, avatar_url: null }), /server did not confirm/i);
  assert.throws(() => requirePersistedAvatarResponse({ success: false, avatar_url: '/avatar' }), /server did not confirm/i);
});

test('server verifies exactly one affected account and reads back the stored avatar key before success', () => {
  const source = readFileSync(new URL('../backend/controllers/AuthController.php', import.meta.url), 'utf8');
  assert.match(source, /\$save->rowCount\(\) !== 1/);
  assert.match(source, /SELECT avatar_key FROM users WHERE id = \? LIMIT 1/);
  assert.match(source, /\$verify->fetchColumn\(\) !== \$avatarKey/);
});

test('seller settings only reports the staged avatar saved after auth refresh matches its URL', () => {
  const source = readFileSync(new URL('../src/pages/seller/SellerSettingsPage.tsx', import.meta.url), 'utf8');
  assert.match(source, /const refreshedUser = await refreshAuth\(\)/);
  assert.match(source, /refreshedUser\.avatar_url !== result\.avatar_url/);
  assert.match(source, /setSuccessMsg\('Store profile and staged identity changes saved successfully\.'/);
});
