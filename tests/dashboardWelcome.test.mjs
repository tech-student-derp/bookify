import assert from 'node:assert/strict';
import test from 'node:test';
import {
  getLocalTimeGreeting,
  getUnreadNotificationLabel,
  usesBackOfficeNotifications,
} from '../src/utils/dashboardWelcome.ts';

test('chooses greeting by the authenticated user\'s local hour', () => {
  assert.equal(getLocalTimeGreeting(0), 'Good Morning');
  assert.equal(getLocalTimeGreeting(11), 'Good Morning');
  assert.equal(getLocalTimeGreeting(12), 'Good Afternoon');
  assert.equal(getLocalTimeGreeting(17), 'Good Afternoon');
  assert.equal(getLocalTimeGreeting(18), 'Good Evening');
  assert.equal(getLocalTimeGreeting(23), 'Good Evening');
});

test('omits zero and unavailable notification counts and formats positive counts', () => {
  assert.equal(getUnreadNotificationLabel(null), null);
  assert.equal(getUnreadNotificationLabel(0), null);
  assert.equal(getUnreadNotificationLabel(1), '1 unread notification');
  assert.equal(getUnreadNotificationLabel(3), '3 unread notifications');
  assert.equal(getUnreadNotificationLabel(-1), null);
});

test('selects existing notification API audience for each role', () => {
  assert.equal(usesBackOfficeNotifications('customer'), false);
  assert.equal(usesBackOfficeNotifications('seller'), false);
  assert.equal(usesBackOfficeNotifications('staff'), true);
  assert.equal(usesBackOfficeNotifications('admin'), true);
});
