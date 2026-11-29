import { useCallback, useEffect, useMemo, useState, type FC, type FormEvent } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { useAuth } from '../../contexts/AuthContext';
import { useCartOverlay } from '../../contexts/CartOverlayContext';
import { getCart, type CartPayload } from '../../services/cartApi';
import { placeCustomerOrder, type CheckoutAddress, type CustomerOrder } from '../../services/checkoutApi';
import './CheckoutPage.css';

const money = new Intl.NumberFormat('en-PH', { style: 'currency', currency: 'PHP' });
const DELIVERY_FEE = 100;

const CheckoutPage: FC = () => {
  const { user } = useAuth();
  const { openCart } = useCartOverlay();
  const navigate = useNavigate();
  const [cart, setCart] = useState<CartPayload | null>(null);
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState('');
  const [order, setOrder] = useState<CustomerOrder | null>(null);
  const [address, setAddress] = useState<CheckoutAddress>(() => ({
    recipient_name: `${user?.first_name ?? ''} ${user?.last_name ?? ''}`.trim(),
    recipient_phone: user?.contact_number ?? '',
    address_line: '', barangay: '', city: '', province: '', region: '', postal_code: '',
  }));

  const loadCart = useCallback(async () => {
    setLoading(true);
    setError('');
    try { setCart(await getCart()); }
    catch (cause) { setError(cause instanceof Error ? cause.message : 'Could not load your cart.'); }
    finally { setLoading(false); }
  }, []);

  useEffect(() => {
    let active = true;
    getCart().then((result) => { if (active) setCart(result); })
      .catch((cause: unknown) => { if (active) setError(cause instanceof Error ? cause.message : 'Could not load your cart.'); })
      .finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, []);

  const eligible = !!cart?.items.length && cart.items.every((item) => item.eligible);
  const deliveryFee = eligible ? DELIVERY_FEE : 0;
  const total = useMemo(() => (cart?.subtotal ?? 0) + deliveryFee, [cart?.subtotal, deliveryFee]);

  const updateAddress = (field: keyof CheckoutAddress, value: string) => {
    setAddress((current) => ({ ...current, [field]: value }));
  };

  const submit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!cart?.items.length) { setError('Your cart is empty. Add a book before checking out.'); return; }
    if (!cart.items.every((item) => item.eligible)) { setError('Remove unavailable cart items before placing your order.'); return; }
    setSubmitting(true);
    setError('');
    try {
      const result = await placeCustomerOrder(address);
      setOrder(result.order);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'Your order could not be placed. Refresh your cart and try again.');
    } finally {
      setSubmitting(false);
    }
  };

  if (order) return (
    <main className="checkout-page">
      <div className="checkout-success">
        <span className="checkout-success-icon"><CheckIcon /></span>
        <span className="checkout-eyebrow">Order received</span>
        <h1>Thank you, {order.recipient_name || user?.first_name}.</h1>
        <p>Your order <strong>#{order.id}</strong> has been placed. {order.status === 'awaiting_seller_confirmation' ? 'Seller confirmation is next; we’ll keep you updated in your notifications.' : 'It is confirmed and will move into Bookify fulfillment.'}</p>
        <div className="checkout-success-summary">
          <div><span>Order status</span><strong>{statusLabel(order.status)}</strong></div>
          <div><span>Payment</span><strong>Cash on delivery · Pending</strong></div>
          <div><span>Order total</span><strong>{money.format(Number(order.total))}</strong></div>
        </div>
        <div className="checkout-success-actions">
          <button type="button" className="checkout-primary-button" onClick={() => navigate('/dashboard?tab=orders')}>View my orders <ArrowIcon /></button>
          <Link to="/books" className="checkout-secondary-link">Continue browsing</Link>
        </div>
      </div>
    </main>
  );

  return (
    <main className="checkout-page">
      <div className="checkout-shell">
        <header className="checkout-heading">
          <div>
            <span className="checkout-eyebrow"><BookIcon /> Bookify checkout</span>
            <h1>Almost on your bookshelf.</h1>
            <p>Confirm where your books should go and review your order before placing it.</p>
          </div>
          <Link to="/books" className="checkout-back-link"><ArrowLeftIcon /> Keep browsing</Link>
        </header>

        {error && <div className="checkout-error" role="alert"><InfoIcon />{error}<button type="button" onClick={() => void loadCart()}>Refresh cart</button></div>}

        {loading ? <div className="checkout-state" role="status">Loading your cart…</div>
          : !cart?.items.length ? (
            <section className="checkout-empty">
              <CartIcon />
              <h2>Your cart is empty</h2>
              <p>Add a physical book to your cart before checking out.</p>
              <Link className="checkout-primary-button checkout-button-link" to="/books">Browse books <ArrowIcon /></Link>
            </section>
          ) : (
            <form className="checkout-layout" onSubmit={(event) => void submit(event)}>
              <div className="checkout-main-column">
                <section className="checkout-card">
                  <div className="checkout-card-heading"><span>01</span><div><h2>Delivery information</h2><p>Enter the recipient and Philippine delivery address.</p></div></div>
                  <div className="checkout-address-grid">
                    <Field label="Recipient name" name="recipient_name" value={address.recipient_name} onChange={updateAddress} required maxLength={200} />
                    <Field label="Mobile number" name="recipient_phone" value={address.recipient_phone} onChange={updateAddress} required maxLength={20} type="tel" placeholder="09171234567" />
                    <Field className="checkout-field-wide" label="House number, street, building" name="address_line" value={address.address_line} onChange={updateAddress} required maxLength={255} autoComplete="street-address" />
                    <Field label="Barangay" name="barangay" value={address.barangay} onChange={updateAddress} required maxLength={120} />
                    <Field label="City / Municipality" name="city" value={address.city} onChange={updateAddress} required maxLength={120} />
                    <Field label="Province" name="province" value={address.province} onChange={updateAddress} required maxLength={120} />
                    <Field label="Region" name="region" value={address.region} onChange={updateAddress} required maxLength={120} />
                    <Field label="Postal code (optional)" name="postal_code" value={address.postal_code} onChange={updateAddress} maxLength={12} autoComplete="postal-code" />
                  </div>
                  <p className="checkout-privacy-note"><ShieldIcon /> This address is attached to this order for delivery and operations handling.</p>
                </section>

                <section className="checkout-card">
                  <div className="checkout-card-heading"><span>02</span><div><h2>Payment method</h2><p>Payment is collected only when the order is delivered.</p></div></div>
                  <div className="checkout-payment-option" aria-label="Selected payment method: Cash on delivery">
                    <span className="checkout-payment-radio" aria-hidden="true"><i /></span>
                    <span className="checkout-payment-icon"><CashIcon /></span>
                    <span className="checkout-payment-copy"><strong>Cash on delivery</strong><small>Pay the delivery staff in cash when your order arrives.</small></span>
                    <span className="checkout-payment-selected">Selected</span>
                  </div>
                  <p className="checkout-payment-note">No online payment is processed. Your payment status will remain pending until Bookify staff records the COD collection.</p>
                </section>
              </div>

              <aside className="checkout-side-column">
                <section className="checkout-card checkout-order-card">
                  <div className="checkout-card-heading"><span>03</span><div><h2>Your books</h2><p>{cart.items.length} {cart.items.length === 1 ? 'item' : 'items'} · <button className="checkout-text-button" type="button" onClick={openCart}>Edit cart</button></p></div></div>
                  <div className="checkout-item-list">
                    {cart.items.map((item) => (
                      <article className={`checkout-item${item.eligible ? '' : ' is-unavailable'}`} key={item.id}>
                        <div className="checkout-item-cover">{item.cover_url ? <img src={item.cover_url} alt="" /> : <BookIcon />}</div>
                        <div className="checkout-item-copy"><strong>{item.title || 'Unavailable book'}</strong><small>{item.author ? `by ${item.author}` : 'Bookify marketplace'}</small><small>Sold by {item.seller_name || 'Bookify'} · Qty {item.quantity}</small>{!item.eligible && <span>{item.reason || 'Unavailable for checkout'}</span>}</div>
                        <strong className="checkout-item-total">{item.subtotal === null ? '—' : money.format(item.subtotal)}</strong>
                      </article>
                    ))}
                  </div>
                  <div className="checkout-totals">
                    <div><span>Books subtotal</span><strong>{money.format(cart.subtotal)}</strong></div>
                    <div><span>Delivery fee <small>Documented flat rate for physical orders</small></span><strong>{eligible ? money.format(deliveryFee) : '—'}</strong></div>
                    <div className="checkout-grand-total"><span>Total due on delivery</span><strong>{eligible ? money.format(total) : '—'}</strong></div>
                  </div>
                  <p className="checkout-commission-note">Seller commission is handled separately and is not added to your total.</p>
                  <button className="checkout-primary-button checkout-place-button" type="submit" disabled={submitting || !eligible}>
                    {submitting ? 'Placing your order…' : 'Place COD order'}{!submitting && <ArrowIcon />}
                  </button>
                  {!eligible && <p className="checkout-unavailable-note">Remove unavailable items from your cart before placing this order.</p>}
                  <p className="checkout-order-terms">By placing your order, you confirm that the delivery details are correct.</p>
                </section>
              </aside>
            </form>
          )}
      </div>
    </main>
  );
};

type FieldProps = {
  label: string;
  name: keyof CheckoutAddress;
  value: string;
  required?: boolean;
  maxLength: number;
  type?: string;
  placeholder?: string;
  autoComplete?: string;
  className?: string;
  onChange: (name: keyof CheckoutAddress, value: string) => void;
};

const Field: FC<FieldProps> = ({ label, name, value, onChange, ...props }) => {
  const { className, ...inputProps } = props;
  return <label className={`checkout-field${className ? ` ${className}` : ''}`} htmlFor={`checkout-${name}`}>
    <span>{label}{inputProps.required && <i aria-hidden="true">*</i>}</span>
    <input id={`checkout-${name}`} name={name} value={value} onChange={(event) => onChange(name, event.target.value)} {...inputProps} />
  </label>;
};

function statusLabel(status: string): string { return status.replaceAll('_', ' '); }

const BookIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M4 5.5A2.5 2.5 0 0 1 6.5 3H20v16H6.5A2.5 2.5 0 0 0 4 21.5z" /><path d="M4 5.5v16M8 7h8M8 10h8" /></svg>;
const ArrowIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6" /></svg>;
const ArrowLeftIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M19 12H5m6 6-6-6 6-6" /></svg>;
const ShieldIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M12 22s8-4 8-11V5l-8-3-8 3v6c0 7 8 11 8 11Z" /><path d="m9 12 2 2 4-4" /></svg>;
const CheckIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.9" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="m5 12 4 4L19 6" /></svg>;
const InfoIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 11v5M12 8h.01" /></svg>;
const CartIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M3 3h2l2.5 12.1a2 2 0 0 0 2 1.6h8.1a2 2 0 0 0 1.9-1.4L22 8H6" /><circle cx="10" cy="20" r="1" /><circle cx="18" cy="20" r="1" /></svg>;
const CashIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><rect x="3" y="6" width="18" height="13" rx="2" /><path d="M7 6V4h10v2M12 10v5m2-3a2 2 0 1 1-4 0 2 2 0 0 1 4 0Z" /></svg>;

export default CheckoutPage;
