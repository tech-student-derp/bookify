import { getCsrfToken } from './authApi';

const LOCATION_API = '/backend/controllers/FulfillmentLocationController.php';
const LOCALITY_API = '/backend/controllers/LocalityController.php';

export interface LocalityOption { code: string; name: string; level: string; }

export interface LocationListingUse {
  id: number;
  title: string;
  format: 'Physical' | 'E-book';
  listing_status: string;
  publication_status: string;
  availability: string;
  is_active: boolean;
}

export interface FulfillmentLocation {
  id: number;
  owner_type: 'seller' | 'bookify';
  seller_id?: number | null;
  label: string;
  fulfillment_location_id?: number;
  street_address?: string;
  locality_entity_id?: number;
  barangay_entity_id?: number | null;
  locality_code?: string | null;
  locality_name?: string | null;
  region_code?: string | null;
  province_code?: string | null;
  special_area_code?: string | null;
  barangay_code?: string | null;
  barangay_name?: string | null;
  locality_label: string;
  locality_is_active?: boolean;
  locality_display?: string;
  postal_code?: string | null;
  pickup_contact_name?: string;
  pickup_contact_number?: string;
  status: 'active' | 'inactive';
  listing_count?: number;
  active_listing_count?: number;
  listings?: LocationListingUse[];
}

export interface FulfillmentLocationInput {
  label: string;
  street_address: string;
  region_code: string;
  province_code: string;
  special_area_code: string;
  locality_code: string;
  barangay_code: string;
  postal_code: string;
  pickup_contact_name: string;
  pickup_contact_number: string;
}

export class LocationApiError extends Error {
  code?: string;
  errors?: Record<string, string>;

  constructor(message: string, code?: string, errors?: Record<string, string>) {
    super(message);
    this.name = 'LocationApiError';
    this.code = code;
    this.errors = errors;
  }
}

interface ApiEnvelope {
  success: boolean;
  message?: string;
  code?: string;
  errors?: Record<string, string>;
}

async function readJson<T extends ApiEnvelope>(response: Response): Promise<T> {
  const data = await response.json() as T;
  if (!response.ok || !data.success) throw new LocationApiError(data.message ?? 'The location request failed.', data.code, data.errors);
  return data;
}

async function locationRequest<T extends ApiEnvelope>(action: string, method: 'GET' | 'POST' = 'GET', body?: Record<string, unknown>): Promise<T> {
  const headers: Record<string, string> = { Accept: 'application/json' };
  if (method === 'POST') {
    headers['Content-Type'] = 'application/json';
    headers['X-CSRF-Token'] = await getCsrfToken();
  }
  const response = await fetch(`${LOCATION_API}?action=${encodeURIComponent(action)}`, {
    method, credentials: 'include', headers,
    body: method === 'POST' ? JSON.stringify(body ?? {}) : undefined,
  });
  return readJson<T>(response);
}

export async function getLocalityOptions(action: 'regions' | 'provinces' | 'special-areas' | 'cities' | 'barangays', parentCode?: string): Promise<LocalityOption[]> {
  const query = new URLSearchParams({ action });
  if (parentCode) query.set('parent_code', parentCode);
  const response = await fetch(`${LOCALITY_API}?${query}`, { credentials: 'omit', headers: { Accept: 'application/json' } });
  const result = await readJson<{ success: true; localities: LocalityOption[] }>(response);
  return result.localities;
}

export async function listSellerLocations(activeOnly = false) {
  const result = await locationRequest<{ success: true; locations: FulfillmentLocation[]; locality_dataset_active: boolean }>(activeOnly ? 'seller-active' : 'seller-list');
  return result.locations;
}

export async function listSellerLocationOptions() {
  const result = await locationRequest<{ success: true; locations: FulfillmentLocation[] }>('seller-options');
  return result.locations;
}

export async function getSellerPrimaryLocation() {
  const result = await locationRequest<{
    success: true;
    has_profile: boolean;
    primary_location_id: number | null;
  }>('seller-primary');
  return result;
}

export async function setSellerPrimaryLocation(primaryLocationId: number | null) {
  const result = await locationRequest<{
    success: true;
    message: string;
    primary_location_id: number | null;
  }>('seller-primary-set', 'POST', { primary_location_id: primaryLocationId });
  return result;
}

export async function listBookifyLocations(activeOnly: boolean) {
  const result = await locationRequest<{ success: true; locations: FulfillmentLocation[] }>(activeOnly ? 'bookify-active' : 'bookify-manage');
  return result.locations;
}

export async function saveSellerLocation(input: FulfillmentLocationInput, id?: number) {
  const body: Record<string, unknown> = id ? { ...input, id } : { ...input };
  return locationRequest<{ success: true; message: string; location_id: number }>(id ? 'seller-update' : 'seller-create', 'POST', body);
}

export async function saveBookifyLocation(input: FulfillmentLocationInput, id?: number) {
  const body: Record<string, unknown> = id ? { ...input, id } : { ...input };
  return locationRequest<{ success: true; message: string; location_id: number }>(id ? 'bookify-update' : 'bookify-create', 'POST', body);
}

export async function setLocationStatus(owner: 'seller' | 'bookify', id: number, status: 'active' | 'inactive') {
  return locationRequest<{ success: true; message: string }>(`${owner === 'seller' ? 'seller' : 'bookify'}-status`, 'POST', { id, status });
}

export async function listActiveBookifyLocationsForListing() {
  const result = await locationRequest<{ success: true; locations: FulfillmentLocation[] }>('bookify-active');
  return result.locations;
}

export function locationErrorMessage(error: unknown, fallback: string): string {
  if (error instanceof Error) return error.message;
  if (error && typeof error === 'object' && 'message' in error && typeof error.message === 'string') return error.message;
  return fallback;
}
