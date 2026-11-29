import { useCallback, useEffect, useMemo, useState, type FC } from 'react';
import { Link } from 'react-router-dom';
import { getCustomerOrder, listCustomerOrders, type CustomerOrder } from '../../../services/checkoutApi';
import './OrdersTab.css';

type OrderFilter = 'all' | 'awaiting' | 'in_progress' | 'delivered' | 'cancelled';
const filters: { id: OrderFilter; label: string }[] = [
  { id: 'all', label: 'All orders' },
  { id: 'awaiting', label: 'Awaiting seller' },
  { id: 'in_progress', label: 'In progress' },
  { id: 'delivered', label: 'Delivered' },
  { id: 'cancelled', label: 'Cancelled' },
];
const money = new Intl.NumberFormat('en-PH', { style: 'currency', currency: 'PHP' });

export const OrdersTab: FC = () => {
  const [orders, setOrders] = useState<CustomerOrder[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [activeFilter, setActiveFilter] = useState<OrderFilter>('all');
  const [selectedId, setSelectedId] = useState<number | null>(null);
  const [selectedOrder, setSelectedOrder] = useState<CustomerOrder | null>(null);
  const [detailLoading, setDetailLoading] = useState(false);

  const refresh = useCallback(async () => {
    setLoading(true);
    setError('');
    try { setOrders((await listCustomerOrders()).orders); }
    catch (cause) { setError(cause instanceof Error ? cause.message : 'Your orders could not be loaded.'); }
    finally { setLoading(false); }
  }, []);

  useEffect(() => {
    let active = true;
    listCustomerOrders().then((result) => { if (active) setOrders(result.orders); })
      .catch((cause: unknown) => { if (active) setError(cause instanceof Error ? cause.message : 'Your orders could not be loaded.'); })
      .finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, []);

  const visibleOrders = useMemo(() => orders.filter((order) => {
    if (activeFilter === 'all') return true;
    if (activeFilter === 'awaiting') return ['pending', 'awaiting_seller_confirmation'].includes(order.status);
    if (activeFilter === 'in_progress') return ['confirmed', 'processing', 'ready_for_dispatch', 'out_for_delivery'].includes(order.status);
    return order.status === activeFilter;
  }), [activeFilter, orders]);

  const openDetails = async (id: number) => {
    if (selectedId === id) { setSelectedId(null); setSelectedOrder(null); return; }
    setSelectedId(id);
    setDetailLoading(true);
    try { setSelectedOrder((await getCustomerOrder(id)).order); }
    catch (cause) { setError(cause instanceof Error ? cause.message : 'Order details could not be loaded.'); }
    finally { setDetailLoading(false); }
  };

  return (
    <div className="customer-orders">
      <header className="customer-orders-heading">
        <div>
          <span>Purchases &amp; deliveries</span>
          <h1>My orders</h1>
          <p>Review your receipts, payment status, and delivery progress.</p>
        </div>
        <button type="button" onClick={() => void refresh()} disabled={loading} aria-label="Refresh orders"><RefreshIcon /> Refresh</button>
      </header>

      <div className="customer-order-filters" role="tablist" aria-label="Filter orders">
        {filters.map((filter) => (
          <button key={filter.id} type="button" role="tab" aria-selected={activeFilter === filter.id} className={activeFilter === filter.id ? 'is-active' : ''} onClick={() => setActiveFilter(filter.id)}>
            {filter.label}<span>{filterCount(filter.id, orders)}</span>
          </button>
        ))}
      </div>

      {error && <div className="customer-order-error" role="alert">{error}</div>}
      {loading ? <div className="customer-order-state" role="status">Loading your orders…</div>
        : !orders.length ? (
          <section className="customer-order-empty">
            <span><BookIcon /></span>
            <h2>No orders yet</h2>
            <p>Your Bookify purchases and order updates will appear here.</p>
            <Link to="/books">Browse books <ArrowIcon /></Link>
          </section>
        ) : !visibleOrders.length ? (
          <div className="customer-order-state">No {filters.find((filter) => filter.id === activeFilter)?.label.toLowerCase()} right now.</div>
        ) : (
          <div className="customer-order-list">
            {visibleOrders.map((order) => (
              <article key={order.id} className="customer-order-card">
                <header className="customer-order-card-heading">
                  <div><span>ORDER REFERENCE</span><h2>#{order.id}</h2></div>
                  <span className={`customer-order-status status-${order.status}`}><i />{statusLabel(order.status)}</span>
                  <time dateTime={normalizeDate(order.created_at)}>{formatDate(order.created_at)}</time>
                </header>
                <div className="customer-order-items">
                  {order.items.map((item, index) => (
                    <div className="customer-order-item" key={item.id ?? `${order.id}-${index}`}>
                      <span className="customer-order-item-icon"><BookIcon /></span>
                      <div><strong>{item.title_snapshot}</strong><small>{item.author_snapshot} · {item.seller_name} · Qty {item.quantity}</small>
                        {item.fulfillment_status === 'declined' && <small className="customer-order-item-note">Unavailable{item.fulfillment_note ? `: ${item.fulfillment_note}` : ''}</small>}
                      </div>
                      <strong>{money.format(Number(item.unit_price) * item.quantity)}</strong>
                    </div>
                  ))}
                </div>
                <footer className="customer-order-card-footer">
                  <div><span>{order.payment_method ? statusLabel(order.payment_method) : 'Payment not recorded'}</span><small>Payment {order.payment_status ? statusLabel(order.payment_status) : 'not recorded'}</small></div>
                  <strong>{money.format(Number(order.total))}</strong>
                  <button type="button" aria-expanded={selectedId === order.id} onClick={() => void openDetails(order.id)}>{selectedId === order.id ? 'Hide details' : 'Order details'}<ChevronIcon /></button>
                </footer>
                {selectedId === order.id && (
                  <section className="customer-order-detail" aria-label={`Details for order ${order.id}`}>
                    {detailLoading && !selectedOrder ? <p role="status">Loading order details…</p> : selectedOrder?.id === order.id ? <>
                      <div><span>Payment method</span><strong>{selectedOrder.payment_method ? statusLabel(selectedOrder.payment_method) : 'Not recorded'}</strong></div>
                      <div><span>Payment status</span><strong>{selectedOrder.payment_status ? statusLabel(selectedOrder.payment_status) : 'Not recorded'}</strong></div>
                      <div><span>Books subtotal</span><strong>{money.format(Number(selectedOrder.subtotal))}</strong></div>
                      <div><span>Delivery fee</span><strong>{money.format(Number(selectedOrder.delivery_fee))}</strong></div>
                      <div className="customer-order-address"><span>Deliver to</span><strong>{selectedOrder.recipient_name}<br />{selectedOrder.recipient_phone}<br />{selectedOrder.address_line}, {selectedOrder.barangay}, {selectedOrder.city}, {selectedOrder.province}, {selectedOrder.region}{selectedOrder.postal_code ? ` ${selectedOrder.postal_code}` : ''}</strong></div>
                    </> : null}
                  </section>
                )}
              </article>
            ))}
          </div>
        )}
    </div>
  );
};

function filterCount(filter: OrderFilter, orders: CustomerOrder[]): number {
  if (filter === 'all') return orders.length;
  if (filter === 'awaiting') return orders.filter((order) => ['pending', 'awaiting_seller_confirmation'].includes(order.status)).length;
  if (filter === 'in_progress') return orders.filter((order) => ['confirmed', 'processing', 'ready_for_dispatch', 'out_for_delivery'].includes(order.status)).length;
  return orders.filter((order) => order.status === filter).length;
}

function statusLabel(value: string): string { return value.replaceAll('_', ' '); }
function normalizeDate(value: string): string { return value.includes('T') ? value : value.replace(' ', 'T') + 'Z'; }
function formatDate(value: string): string {
  const date = new Date(normalizeDate(value));
  return Number.isNaN(date.getTime()) ? value : date.toLocaleDateString('en-PH', { year: 'numeric', month: 'short', day: 'numeric' });
}

const BookIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M4 5.5A2.5 2.5 0 0 1 6.5 3H20v16H6.5A2.5 2.5 0 0 0 4 21.5z" /><path d="M4 5.5v16M8 7h8M8 10h8" /></svg>;
const ArrowIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6" /></svg>;
const ChevronIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="m7 10 5 5 5-5" /></svg>;
const RefreshIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M20 7v5h-5M4 17v-5h5" /><path d="M5.6 9A7 7 0 0 1 18 6l2 2M4 16l2 2a7 7 0 0 0 12.4-3" /></svg>;
