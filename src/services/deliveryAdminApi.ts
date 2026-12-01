import { getCsrfToken } from './authApi';

export type DeliveryZoneCode = 'nearby' | 'same_region' | 'other_regions' | 'inter_island_distant';
export type RulesetStatus = 'draft' | 'approved' | 'active' | 'retired';
export type StaffCapabilityCode = 'delivery_driver' | 'cash_handler' | 'delivery_dispatcher';

export interface DeliveryZoneRulesetSummary {
  id: number;
  version_code: string;
  psgc_dataset_version_id: number;
  psgc_edition_code: string;
  psgc_status: string;
  status: RulesetStatus;
  active_slot: number | null;
  created_at: string;
  reviewed_at: string | null;
  approved_at: string | null;
  activated_at: string | null;
  retired_at: string | null;
  rate_count: number;
  override_count: number;
}

export interface PsgcDatasetOption {
  id: number;
  edition_code: string;
  release_name: string;
  status: string;
}

export interface DeliveryZoneRate {
  zone_code: DeliveryZoneCode;
  fee: string;
  created_at: string;
}

export interface DeliveryZonePairOverride {
  origin_locality_entity_id: number;
  destination_locality_entity_id: number;
  zone_code: 'inter_island_distant';
  rationale: string;
  reviewed_at: string;
  origin_name: string;
  origin_code: string;
  destination_name: string;
  destination_code: string;
}

export interface DeliveryZoneRulesetEvent {
  id: number;
  event_type: 'created' | 'value_changed' | 'reviewed' | 'approved' | 'activated' | 'retired';
  change_key: string;
  previous_value: string | null;
  new_value: string;
  reason: string;
  request_key: string;
  occurred_at: string;
  admin_name: string;
}

export interface LocalitySearchOption {
  entity_id: number;
  psgc_code: string;
  name: string;
}

export interface StaffCapabilityState {
  user_id: number;
  capability: StaffCapabilityCode;
  status: 'active' | 'inactive';
  granted_at: string;
  grant_reason: string;
  granted_by_name: string;
  revoked_at: string | null;
  revoke_reason: string | null;
  revoked_by_name: string | null;
}

export interface StaffCapabilityUser {
  id: number;
  first_name: string;
  last_name: string;
  email: string;
  account_status: 'active' | 'suspended';
  is_verified: number | boolean;
  capabilities: Partial<Record<StaffCapabilityCode, StaffCapabilityState>>;
}

export interface StaffCapabilityEvent {
  id: number;
  user_id: number;
  capability: StaffCapabilityCode;
  event_type: 'granted' | 'revoked' | 'reactivated';
  previous_status: 'active' | 'inactive' | null;
  new_status: 'active' | 'inactive';
  reason: string;
  request_key: string;
  occurred_at: string;
  admin_name: string;
}

export function makeRequestKey(prefix: string): string {
  const rand = typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function'
    ? crypto.randomUUID().replaceAll('-', '').slice(0, 20)
    : `${Date.now()}_${Math.random().toString(36).slice(2, 10)}`;
  return `${prefix}:${rand}`.slice(0, 80);
}

async function deliveryAdminRequest<T>(
  action: string,
  options: { method?: 'GET' | 'POST'; params?: Record<string, string>; body?: Record<string, unknown> } = {},
): Promise<T> {
  const method = options.method ?? 'GET';
  const query = new URLSearchParams({ action, ...options.params });
  const headers: Record<string, string> = { Accept: 'application/json' };
  if (method === 'POST') {
    headers['Content-Type'] = 'application/json';
    headers['X-CSRF-Token'] = await getCsrfToken();
  }
  const response = await fetch(`/backend/controllers/DeliveryAdminController.php?${query}`, {
    method,
    credentials: 'include',
    headers,
    body: method === 'POST' ? JSON.stringify(options.body ?? {}) : undefined,
  });
  const data = (await response.json()) as { success: boolean; message?: string } & Record<string, unknown>;
  if (!response.ok || !data.success) {
    throw new Error(data.message || 'Delivery administration request failed.');
  }
  return data as T;
}

export function listDeliveryRulesets() {
  return deliveryAdminRequest<{ rulesets: DeliveryZoneRulesetSummary[]; psgc_datasets: PsgcDatasetOption[] }>('rulesets');
}

export function getDeliveryRuleset(id: number) {
  return deliveryAdminRequest<{
    ruleset: DeliveryZoneRulesetSummary & { reviewed_by: number | null; approved_by: number | null; activated_by: number | null; retired_by: number | null };
    rates: DeliveryZoneRate[];
    overrides: DeliveryZonePairOverride[];
    events: DeliveryZoneRulesetEvent[];
  }>('ruleset', { params: { id: String(id) } });
}

export function searchDeliveryLocalities(psgcDatasetVersionId: number, q: string) {
  return deliveryAdminRequest<{ localities: LocalitySearchOption[] }>('localities', {
    params: { psgc_dataset_version_id: String(psgcDatasetVersionId), q },
  });
}

export function createDeliveryRuleset(body: { version_code: string; psgc_dataset_version_id: number; reason: string; request_key: string }) {
  return deliveryAdminRequest<{ message: string; ruleset_id: number }>('ruleset-create', { method: 'POST', body });
}

export function setDeliveryZoneRate(body: { rule_set_id: number; zone_code: DeliveryZoneCode; fee: string; reason: string; request_key: string }) {
  return deliveryAdminRequest<{ message: string; review_invalidated?: boolean }>('ruleset-set-rate', { method: 'POST', body });
}

export function addDeliveryPairOverride(body: {
  rule_set_id: number;
  origin_locality_entity_id: number;
  destination_locality_entity_id: number;
  rationale: string;
  request_key: string;
}) {
  return deliveryAdminRequest<{ message: string; review_invalidated?: boolean }>('ruleset-add-override', { method: 'POST', body });
}

export function removeDeliveryPairOverride(body: {
  rule_set_id: number;
  origin_locality_entity_id: number;
  destination_locality_entity_id: number;
  reason: string;
  request_key: string;
}) {
  return deliveryAdminRequest<{ message: string; review_invalidated?: boolean }>('ruleset-remove-override', { method: 'POST', body });
}

export function transitionDeliveryRuleset(body: {
  rule_set_id: number;
  target_status: 'reviewed' | 'approved' | 'active' | 'retired';
  reason: string;
  request_key: string;
}) {
  return deliveryAdminRequest<{ message: string }>('ruleset-transition', { method: 'POST', body });
}

export function listStaffCapabilities() {
  return deliveryAdminRequest<{ staff: StaffCapabilityUser[] }>('staff-capabilities');
}

export function getStaffCapabilityHistory(userId: number) {
  return deliveryAdminRequest<{ events: StaffCapabilityEvent[] }>('staff-capability-history', { params: { user_id: String(userId) } });
}

export function grantStaffCapability(body: { user_id: number; capability: StaffCapabilityCode; reason: string; request_key: string }) {
  return deliveryAdminRequest<{ message: string }>('capability-grant', { method: 'POST', body });
}

export function revokeStaffCapability(body: { user_id: number; capability: StaffCapabilityCode; reason: string; request_key: string }) {
  return deliveryAdminRequest<{ message: string }>('capability-revoke', { method: 'POST', body });
}
