import { useCallback, useEffect, useState, type FC } from 'react';
import { Link } from 'react-router-dom';
import { decideSellerOrderItem, listSellerOrderItems, type SellerOrderItem } from '../../services/sellerOrderApi';
import './SellerOrdersPage.css';

const money = new Intl.NumberFormat('en-PH', { style: 'currency', currency: 'PHP' });

export const SellerOrdersPage: FC = () => {
  const [items, setItems] = useState<SellerOrderItem[]>([]);
  const [loading, setLoading] = useState(true);
  const [busyId, setBusyId] = useState<number | null>(null);
  const [declineId, setDeclineId] = useState<number | null>(null);
  const [declineNote, setDeclineNote] = useState('');
  const [error, setError] = useState('');

  const refresh = useCallback(async () => {
    setLoading(true);
    setError('');
    try { setItems((await listSellerOrderItems()).items); }
    catch (cause) { setError(cause instanceof Error ? cause.message : 'Orders could not be loaded.'); }
    finally { setLoading(false); }
  }, []);

  useEffect(() => {
    let active = true;
    listSellerOrderItems().then((result) => { if (active) setItems(result.items); })
      .catch((cause: unknown) => { if (active) setError(cause instanceof Error ? cause.message : 'Orders could not be loaded.'); })
      .finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, []);

  const decide = async (itemId: number, decision: 'confirmed' | 'declined', note = '') => {
    setBusyId(itemId);
    setError('');
    try {
      await decideSellerOrderItem(itemId, decision, note);
      setDeclineId(null);
      setDeclineNote('');
      await refresh();
    } catch (cause) { setError(cause instanceof Error ? cause.message : 'The item decision could not be saved.'); }
    finally { setBusyId(null); }
  };

  const pendingCount = items.filter((item) => item.fulfillment_status === 'pending').length;

  return (
    <div className="seller-orders-page">
      <header className="seller-orders-heading">
        <div><span>Seller workspace</span><h1>Customer orders</h1><p>Confirm the availability of books ordered from your store.</p></div>
        <div className="seller-orders-heading-actions"><span>{pendingCount} awaiting your response</span><button type="button" onClick={() => void refresh()} disabled={loading}><RefreshIcon /> Refresh</button></div>
      </header>
      <div className="seller-orders-info"><BookIcon /><p>Only order items assigned to your seller account appear here. Customer delivery addresses remain private; Bookify staff manages courier dispatch.</p></div>
      {error && <div className="seller-orders-error" role="alert">{error}</div>}
      {loading ? <div className="seller-orders-state" role="status">Loading seller orders…</div>
        : !items.length ? <section className="seller-orders-empty"><span><BookIcon /></span><h2>No customer orders yet</h2><p>Orders for your books will appear here when customers check out.</p><Link to="/seller/listings">Review your listings <ArrowIcon /></Link></section>
          : <div className="seller-orders-list">
            {items.map((item) => (
              <article className="seller-order-card" key={item.item_id}>
                <header><div><span>ORDER #{item.order_id}</span><time dateTime={normalizeDate(item.fulfillment_updated_at || item.created_at)}>{formatDate(item.fulfillment_updated_at || item.created_at)}</time></div><Status value={item.fulfillment_status} /></header>
                <div className="seller-order-card-body">
                  <div className="seller-order-book-icon"><BookIcon /></div>
                  <div className="seller-order-book-copy"><h2>{item.title_snapshot}</h2><p>{item.author_snapshot}{item.condition_snapshot ? ` · ${item.condition_snapshot}` : ''}</p><small>Qty {item.quantity} · {money.format(Number(item.unit_price))} each</small></div>
                  <strong className="seller-order-line-total">{money.format(Number(item.unit_price) * item.quantity)}</strong>
                </div>
                <div className="seller-order-customer"><span>Customer</span><strong>{item.customer_name}</strong><small>{item.city}, {item.province}</small></div>
                {item.fulfillment_status === 'pending' && item.order_status === 'awaiting_seller_confirmation' && (
                  <div className="seller-order-actions">
                    <button className="seller-order-confirm" type="button" disabled={busyId === item.item_id} onClick={() => void decide(item.item_id, 'confirmed')}>{busyId === item.item_id ? 'Saving…' : 'Confirm availability'}<CheckIcon /></button>
                    {declineId === item.item_id ? (
                      <form onSubmit={(event) => { event.preventDefault(); void decide(item.item_id, 'declined', declineNote.trim()); }}>
                        <label htmlFor={`seller-decline-${item.item_id}`}>Why can’t you fulfill this book?</label>
                        <textarea id={`seller-decline-${item.item_id}`} rows={2} maxLength={1000} required value={declineNote} onChange={(event) => setDeclineNote(event.target.value)} />
                        <div><button type="button" onClick={() => { setDeclineId(null); setDeclineNote(''); }}>Keep item</button><button type="submit" disabled={busyId === item.item_id || !declineNote.trim()}>{busyId === item.item_id ? 'Saving…' : 'Mark unavailable'}</button></div>
                      </form>
                    ) : <button className="seller-order-decline" type="button" disabled={busyId === item.item_id} onClick={() => { setDeclineId(item.item_id); setDeclineNote(''); }}>Can’t fulfill</button>}
                  </div>
                )}
                {item.fulfillment_status === 'declined' && item.fulfillment_note && <p className="seller-order-saved-note">Your note: {item.fulfillment_note}</p>}
              </article>
            ))}
          </div>}
    </div>
  );
};

const Status: FC<{ value: string }> = ({ value }) => <span className={`seller-order-status status-${value}`}><i />{value.replaceAll('_', ' ')}</span>;
function normalizeDate(value: string): string { return value.includes('T') ? value : value.replace(' ', 'T') + 'Z'; }
function formatDate(value: string): string { const date = new Date(normalizeDate(value)); return Number.isNaN(date.getTime()) ? value : date.toLocaleString('en-PH'); }

const BookIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M4 5.5A2.5 2.5 0 0 1 6.5 3H20v16H6.5A2.5 2.5 0 0 0 4 21.5z" /><path d="M4 5.5v16M8 7h8M8 10h8" /></svg>;
const ArrowIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6" /></svg>;
const CheckIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="m5 12 4 4L19 6" /></svg>;
const RefreshIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M20 7v5h-5M4 17v-5h5" /><path d="M5.6 9A7 7 0 0 1 18 6l2 2M4 16l2 2a7 7 0 0 0 12.4-3" /></svg>;

export default SellerOrdersPage;
