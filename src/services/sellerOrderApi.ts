import { getCsrfToken } from './authApi';

export interface SellerOrderItem {
  item_id: number;
  order_id: number;
  title_snapshot: string;
  author_snapshot: string;
  condition_snapshot: string | null;
  quantity: number;
  unit_price: string;
  fulfillment_status: 'pending' | 'confirmed' | 'declined' | 'dispatched' | 'access_granted';
  fulfillment_note: string | null;
  fulfillment_updated_at: string | null;
  created_at: string;
  order_status: string;
  customer_name: string;
  city: string;
  province: string;
}

async function sellerOrderRequest<T>(action: string, body?: Record<string, unknown>): Promise<T> {
  const method = body ? 'POST' : 'GET';
  const headers: Record<string, string> = { Accept: 'application/json' };
  if (body) {
    headers['Content-Type'] = 'application/json';
    headers['X-CSRF-Token'] = await getCsrfToken();
  }
  const response = await fetch(`/backend/controllers/SellerOrderController.php?action=${encodeURIComponent(action)}`, {
    method, credentials: 'include', headers, body: body ? JSON.stringify(body) : undefined,
  });
  const data = await response.json() as { success: boolean; message?: string } & Record<string, unknown>;
  if (!response.ok || !data.success) throw new Error(data.message || 'Seller orders are unavailable.');
  return data as T;
}

export function listSellerOrderItems() { return sellerOrderRequest<{ items: SellerOrderItem[] }>('list'); }
export function decideSellerOrderItem(itemId: number, decision: 'confirmed' | 'declined', note = '') {
  return sellerOrderRequest<{ message: string }>('decision', { item_id: itemId, decision, note });
}
