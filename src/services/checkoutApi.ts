import { getCsrfToken } from './authApi';
import { CART_UPDATED_EVENT, getCart } from './cartApi';

export interface CheckoutAddress {
  recipient_name: string;
  recipient_phone: string;
  address_line: string;
  barangay: string;
  city: string;
  province: string;
  region: string;
  postal_code: string;
}

export interface CustomerOrderItem {
  id?: number;
  order_id?: number;
  title_snapshot: string;
  author_snapshot: string;
  condition_snapshot: string | null;
  format_snapshot: string;
  quantity: number;
  unit_price: string;
  seller_name: string;
  fulfillment_status: 'pending' | 'confirmed' | 'declined' | 'dispatched' | 'access_granted';
  fulfillment_note?: string | null;
}

export interface CustomerOrder {
  id: number;
  status: string;
  subtotal: string;
  delivery_fee: string;
  total: string;
  payment_method: 'cash_on_delivery' | null;
  payment_status: 'pending' | 'paid' | null;
  cancellation_status: string;
  created_at: string;
  item_count?: number;
  items: CustomerOrderItem[];
  recipient_name?: string;
  recipient_phone?: string;
  address_line?: string;
  barangay?: string;
  city?: string;
  province?: string;
  region?: string;
  postal_code?: string | null;
}

async function checkoutRequest<T>(action: string, options: { method?: 'GET' | 'POST'; body?: Record<string, unknown>; params?: Record<string, string> } = {}): Promise<T> {
  const method = options.method ?? 'GET';
  const query = new URLSearchParams({ action, ...options.params });
  const headers: Record<string, string> = { Accept: 'application/json' };
  if (method === 'POST') {
    headers['Content-Type'] = 'application/json';
    headers['X-CSRF-Token'] = await getCsrfToken();
  }
  const response = await fetch(`/backend/controllers/CheckoutController.php?${query}`, {
    method, credentials: 'include', headers,
    body: method === 'POST' ? JSON.stringify(options.body ?? {}) : undefined,
  });
  const data = await response.json() as { success: boolean; message?: string } & Record<string, unknown>;
  if (!response.ok || !data.success) throw new Error(data.message || 'Checkout is unavailable.');
  return data as T;
}

export function placeCustomerOrder(address: CheckoutAddress) {
  return checkoutRequest<{ message: string; order: CustomerOrder }>('place', { method: 'POST', body: { address } }).then((result) => {
    void getCart().then((cart) => {
      window.dispatchEvent(new CustomEvent(CART_UPDATED_EVENT, { detail: cart }));
    }).catch(() => {
      window.dispatchEvent(new CustomEvent(CART_UPDATED_EVENT, { detail: { items: [], item_count: 0, subtotal: 0 } }));
    });
    return result;
  });
}

export function listCustomerOrders() {
  return checkoutRequest<{ orders: CustomerOrder[] }>('orders');
}

export function getCustomerOrder(id: number) {
  return checkoutRequest<{ order: CustomerOrder }>('order', { params: { id: String(id) } });
}
