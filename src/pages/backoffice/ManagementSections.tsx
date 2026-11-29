import { type FC, useEffect, useState, type FormEvent } from 'react';
import { createStaffAccount } from '../../services/authApi';
import {
  listUsers, getUserDetails, setUserStatus, listStaff, updateStaff,
  listSellerApplications, reviewSellerApplication, listListings, createBookifyListing, reviewListing,
  getListingDetails, type ManagedUser, type ManagedStaff, type SellerApplicationRecord, type ManagedListing,
  type ListingDetails, type ListingReviewHistory,
} from '../../services/adminApi';
import { listActiveBookifyLocationsForListing, locationErrorMessage, type FulfillmentLocation } from '../../services/fulfillmentLocationApi';

const dateText = (value: string | null) => value ? new Date(value.replace(' ', 'T') + (value.endsWith('Z') ? '' : 'Z')).toLocaleDateString('en-PH') : '—';
const money = (value: string | number) => new Intl.NumberFormat('en-PH', { style: 'currency', currency: 'PHP' }).format(Number(value));

const SectionHeading: FC<{ eyebrow: string; title: string; description: string; action?: React.ReactNode }> = ({ eyebrow, title, description, action }) => <div className="bo-management-heading"><div><span className="bo-eyebrow">{eyebrow}</span><h1>{title}</h1><p>{description}</p></div>{action}</div>;
const StatusPill: FC<{ value: string }> = ({ value }) => <span className={`bo-pill ${value.toLowerCase()}`}>{value.replace('_', ' ')}</span>;
const ErrorNotice: FC<{ text: string }> = ({ text }) => text ? <div className="bo-alert" role="alert"><strong>Request failed</strong><span>{text}</span></div> : null;

const TableState: FC<{ loading: boolean; error: string; empty: boolean; emptyText: string }> = ({ loading, error, empty, emptyText }) => loading ? <div className="bo-table-state" role="status">Loading records…</div> : error ? <div className="bo-table-state">Records could not be loaded.</div> : empty ? <div className="bo-table-state">{emptyText}</div> : null;

const Pager: FC<{ page: number; perPage: number; total: number; onPage: (next: number) => void }> = ({ page, perPage, total, onPage }) => <div className="bo-pager"><span>{total ? `${(page - 1) * perPage + 1}–${Math.min(page * perPage, total)} of ${total}` : '0 records'}</span><div><button disabled={page <= 1} onClick={() => onPage(page - 1)}>Previous</button><span>Page {page}</span><button disabled={page * perPage >= total} onClick={() => onPage(page + 1)}>Next</button></div></div>;

const ConfirmDialog: FC<{ title: string; message: string; reasonRequired?: boolean; confirmLabel: string; onConfirm: (reason: string) => Promise<void>; onClose: () => void }> = ({ title, message, reasonRequired = false, confirmLabel, onConfirm, onClose }) => {
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const submit = async () => {
    if (reasonRequired && !reason.trim()) { setError('Please provide a reason.'); return; }
    setBusy(true); setError('');
    try { await onConfirm(reason.trim()); onClose(); }
    catch (cause) { setError(cause instanceof Error ? cause.message : 'The action could not be completed.'); }
    finally { setBusy(false); }
  };
  return <div className="bo-modal-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget && !busy) onClose(); }}><section className="bo-modal" role="dialog" aria-modal="true" aria-labelledby="bo-modal-title"><header><h2 id="bo-modal-title">{title}</h2><button type="button" onClick={onClose} aria-label="Close dialog" disabled={busy}>×</button></header><div className="bo-modal-body"><p>{message}</p>{reasonRequired && <label>Reason<textarea rows={3} value={reason} onChange={(event) => setReason(event.target.value)} maxLength={1000} autoFocus /></label>}{error && <p className="bo-inline-error" role="alert">{error}</p>}</div><footer><button className="bo-button secondary" onClick={onClose} disabled={busy}>Cancel</button><button className="bo-button primary" onClick={submit} disabled={busy}>{busy ? 'Saving…' : confirmLabel}</button></footer></section></div>;
};

const UserDetailsDrawer: FC<{ id: number; onClose: () => void; onChange: () => void }> = ({ id, onClose, onChange }) => {
  const [data, setData] = useState<Awaited<ReturnType<typeof getUserDetails>> | null>(null);
  const [error, setError] = useState('');
  const [dialog, setDialog] = useState<'suspend' | 'active' | null>(null);
  useEffect(() => { let live = true; getUserDetails(id).then((result) => { if (live) setData(result); }).catch((cause: unknown) => { if (live) setError(cause instanceof Error ? cause.message : 'User details unavailable.'); }); return () => { live = false; }; }, [id]);
  return <div className="bo-drawer-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget) onClose(); }}><aside className="bo-drawer" role="dialog" aria-modal="true" aria-labelledby="user-drawer-title"><header><div><span className="bo-eyebrow">ACCOUNT DETAILS</span><h2 id="user-drawer-title">{data ? `${data.user.first_name} ${data.user.last_name}` : 'User details'}</h2></div><button onClick={onClose} aria-label="Close details">×</button></header>{error ? <div className="bo-drawer-content"><ErrorNotice text={error} /></div> : !data ? <div className="bo-drawer-content">Loading account…</div> : <div className="bo-drawer-content"><dl className="bo-detail-list"><dt>Email</dt><dd>{data.user.email}</dd><dt>Contact</dt><dd>{data.user.contact_number || 'Not provided'}</dd><dt>Role</dt><dd><StatusPill value={data.user.role} /></dd><dt>Account</dt><dd><StatusPill value={data.user.account_status} /></dd><dt>Email verified</dt><dd>{data.user.is_verified ? 'Yes' : 'No'}</dd><dt>Registered</dt><dd>{dateText(data.user.created_at)}</dd></dl><section className="bo-drawer-section"><h3>Seller applications</h3>{data.seller_applications.length ? data.seller_applications.map((app) => <div className="bo-drawer-row" key={app.id}><span>Application #{app.id}<small>{dateText(app.applied_at)}{app.notes ? ` · ${app.notes}` : ''}</small></span><StatusPill value={app.status} /></div>) : <p>No seller application records.</p>}</section><section className="bo-drawer-section"><h3>Order history</h3>{!data.order_history_available ? <p>Order history is unavailable until the operations migration is applied.</p> : data.order_history.length ? data.order_history.map((order) => <div className="bo-drawer-row" key={order.id}><span>Order #{order.id}<small>{dateText(order.created_at)}</small></span><span><StatusPill value={order.status} /> <small>{money(order.total)}</small></span></div>) : <p>No orders on record.</p>}</section>{data.user.role !== 'admin' && data.user.role !== 'staff' && <div className="bo-drawer-actions"><button className="bo-button danger" onClick={() => setDialog(data.user.account_status === 'active' ? 'suspend' : 'active')}>{data.user.account_status === 'active' ? 'Suspend account' : 'Reactivate account'}</button></div>}</div>}{dialog && data && <ConfirmDialog title={dialog === 'suspend' ? 'Suspend account?' : 'Reactivate account?'} message={dialog === 'suspend' ? 'This user will be blocked from signing in. The account can be reactivated later.' : 'This user will be able to sign in again.'} reasonRequired={dialog === 'suspend'} confirmLabel={dialog === 'suspend' ? 'Suspend account' : 'Reactivate'} onClose={() => setDialog(null)} onConfirm={async (reason) => { await setUserStatus({ user_id: id, status: dialog === 'suspend' ? 'suspended' : 'active', reason }); onChange(); setData(await getUserDetails(id)); }} />}</aside></div>;
};

export const UsersManagement: FC = () => {
  const [users, setUsers] = useState<ManagedUser[]>([]); const [total, setTotal] = useState(0); const [page, setPage] = useState(1);
  const [query, setQuery] = useState(''); const [role, setRole] = useState(''); const [status, setStatus] = useState('');
  const [loading, setLoading] = useState(true); const [error, setError] = useState(''); const [selectedId, setSelectedId] = useState<number | null>(null); const [reload, setReload] = useState(0);
  useEffect(() => { let live = true; listUsers({ page: String(page), per_page: '20', q: query, role, status }).then((result) => { if (live) { setUsers(result.users); setTotal(result.total); setError(''); } }).catch((cause: unknown) => { if (live) setError(cause instanceof Error ? cause.message : 'Could not load users.'); }).finally(() => { if (live) setLoading(false); }); return () => { live = false; }; }, [page, query, role, status, reload]);
  const filter = (update: () => void) => { setLoading(true); setPage(1); update(); };
  return <>
    <SectionHeading eyebrow="USER MANAGEMENT" title="People" description="Search accounts and review status. Passwords and authentication secrets are never shown." />
    <ErrorNotice text={error} />
    <section className="bo-table-panel"><div className="bo-table-toolbar"><input aria-label="Search users" placeholder="Search name or email" value={query} onChange={(event) => filter(() => setQuery(event.target.value))} /><select aria-label="Filter by role" value={role} onChange={(event) => filter(() => setRole(event.target.value))}><option value="">All roles</option><option value="customer">Customer</option><option value="seller">Seller</option><option value="staff">Staff</option><option value="admin">Admin</option></select><select aria-label="Filter by status" value={status} onChange={(event) => filter(() => setStatus(event.target.value))}><option value="">All account statuses</option><option value="active">Active</option><option value="suspended">Suspended</option></select></div><div className="bo-table-scroll"><table className="bo-table"><thead><tr><th>User</th><th>Role</th><th>Status</th><th>Verified</th><th>Joined</th><th /></tr></thead><tbody>{users.map((row) => <tr key={row.id}><td><strong>{row.first_name} {row.last_name}</strong><small>{row.email}</small></td><td><StatusPill value={row.role} /></td><td><StatusPill value={row.account_status} /></td><td>{row.is_verified ? 'Verified' : 'Unverified'}</td><td>{dateText(row.created_at)}</td><td><button className="bo-row-action" onClick={() => setSelectedId(row.id)}>View</button></td></tr>)}</tbody></table></div><TableState loading={loading} error={error} empty={!users.length} emptyText="No users match these filters." /><Pager page={page} perPage={20} total={total} onPage={(next) => { setLoading(true); setPage(next); }} /></section>
    {selectedId !== null && <UserDetailsDrawer id={selectedId} onClose={() => setSelectedId(null)} onChange={() => setReload((value) => value + 1)} />}
  </>;
};

const StaffEditor: FC<{ staff?: ManagedStaff; onClose: () => void; onSaved: () => void }> = ({ staff, onClose, onSaved }) => {
  const [first, setFirst] = useState(staff?.first_name ?? ''); const [last, setLast] = useState(staff?.last_name ?? '');
  const [email, setEmail] = useState(staff?.email ?? ''); const [phone, setPhone] = useState(staff?.contact_number ?? '');
  const [password, setPassword] = useState(''); const [status, setStatus] = useState<ManagedStaff['account_status']>(staff?.account_status ?? 'active');
  const [busy, setBusy] = useState(false); const [error, setError] = useState('');
  const submit = async (event: FormEvent) => {
    event.preventDefault(); setBusy(true); setError('');
    try {
      if (staff) await updateStaff({ staff_id: staff.id, first_name: first, last_name: last, email, contact_number: phone, status });
      else await createStaffAccount({ first_name: first, last_name: last, email, password, confirm_password: password, contact_number: phone });
      onSaved(); onClose();
    } catch (cause) { setError(cause instanceof Error ? cause.message : 'Could not save staff account.'); }
    finally { setBusy(false); }
  };
  return <div className="bo-modal-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget && !busy) onClose(); }}><form className="bo-modal" role="dialog" aria-modal="true" onSubmit={submit}><header><h2>{staff ? 'Edit staff account' : 'Create staff account'}</h2><button type="button" onClick={onClose} aria-label="Close dialog">×</button></header><div className="bo-modal-body bo-form-grid"><label>First name<input required maxLength={100} value={first} onChange={(event) => setFirst(event.target.value)} /></label><label>Last name<input required maxLength={100} value={last} onChange={(event) => setLast(event.target.value)} /></label><label>Email<input required type="email" maxLength={254} value={email} onChange={(event) => setEmail(event.target.value)} /></label><label>Contact number<input value={phone} maxLength={20} onChange={(event) => setPhone(event.target.value)} placeholder="Optional" /></label>{staff ? <label>Account status<select value={status} onChange={(event) => setStatus(event.target.value as ManagedStaff['account_status'])}><option value="active">Active</option><option value="suspended">Suspended</option></select></label> : <label className="bo-form-wide">Temporary password<input required type="password" minLength={8} value={password} onChange={(event) => setPassword(event.target.value)} autoComplete="new-password" /><small>Must include uppercase, lowercase, number, and special character.</small></label>}{error && <p className="bo-inline-error bo-form-wide" role="alert">{error}</p>}</div><footer><button type="button" className="bo-button secondary" onClick={onClose} disabled={busy}>Cancel</button><button className="bo-button primary" type="submit" disabled={busy}>{busy ? 'Saving…' : staff ? 'Save changes' : 'Create account'}</button></footer></form></div>;
};

export const StaffManagement: FC = () => {
  const [staff, setStaff] = useState<ManagedStaff[]>([]); const [total, setTotal] = useState(0); const [page, setPage] = useState(1); const [query, setQuery] = useState('');
  const [loading, setLoading] = useState(true); const [error, setError] = useState(''); const [editor, setEditor] = useState<ManagedStaff | null | 'new'>(null); const [reload, setReload] = useState(0);
  useEffect(() => { let live = true; listStaff({ page: String(page), per_page: '20', q: query }).then((result) => { if (live) { setStaff(result.staff); setTotal(result.total); setError(''); } }).catch((cause: unknown) => { if (live) setError(cause instanceof Error ? cause.message : 'Could not load staff accounts.'); }).finally(() => { if (live) setLoading(false); }); return () => { live = false; }; }, [page, query, reload]);
  return <>
    <SectionHeading eyebrow="STAFF MANAGEMENT" title="Staff accounts" description="Provision and maintain internal staff accounts. Admin roles cannot be assigned here." action={<button className="bo-button primary" onClick={() => setEditor('new')}>＋ Add staff</button>} />
    <ErrorNotice text={error} />
    <section className="bo-table-panel"><div className="bo-table-toolbar"><input aria-label="Search staff" placeholder="Search staff name or email" value={query} onChange={(event) => { setLoading(true); setPage(1); setQuery(event.target.value); }} /></div><div className="bo-table-scroll"><table className="bo-table"><thead><tr><th>Staff member</th><th>Contact</th><th>Status</th><th>Verified</th><th>Created</th><th /></tr></thead><tbody>{staff.map((row) => <tr key={row.id}><td><strong>{row.first_name} {row.last_name}</strong><small>{row.email}</small></td><td>{row.contact_number || '—'}</td><td><StatusPill value={row.account_status} /></td><td>{row.is_verified ? 'Verified' : 'Unverified'}</td><td>{dateText(row.created_at)}</td><td><button className="bo-row-action" onClick={() => setEditor(row)}>Edit</button></td></tr>)}</tbody></table></div><TableState loading={loading} error={error} empty={!staff.length} emptyText="No staff accounts found." /><Pager page={page} perPage={20} total={total} onPage={(next) => { setLoading(true); setPage(next); }} /></section>
    {editor !== null && <StaffEditor staff={editor === 'new' ? undefined : editor} onClose={() => setEditor(null)} onSaved={() => setReload((value) => value + 1)} />}
  </>;
};

export const SellerManagement: FC<{ canReviewDecisions: boolean }> = ({ canReviewDecisions }) => {
  const [rows, setRows] = useState<SellerApplicationRecord[]>([]); const [total, setTotal] = useState(0); const [page, setPage] = useState(1); const [status, setStatus] = useState('pending'); const [query, setQuery] = useState('');
  const [loading, setLoading] = useState(true); const [error, setError] = useState(''); const [selected, setSelected] = useState<SellerApplicationRecord | null>(null); const [decision, setDecision] = useState<'approved' | 'rejected' | null>(null); const [reload, setReload] = useState(0);
  useEffect(() => { let live = true; listSellerApplications({ page: String(page), per_page: '20', status, q: query }).then((result) => { if (live) { setRows(result.applications); setTotal(result.total); setError(''); } }).catch((cause: unknown) => { if (live) setError(cause instanceof Error ? cause.message : 'Could not load seller applications.'); }).finally(() => { if (live) setLoading(false); }); return () => { live = false; }; }, [page, status, query, reload]);
  return <>
    <SectionHeading eyebrow="SELLER MANAGEMENT" title="Seller applications" description="Review applications from verified customer accounts. Approval grants seller role privileges." />
    <ErrorNotice text={error} />
    <section className="bo-table-panel"><div className="bo-table-toolbar"><input aria-label="Search seller applications" placeholder="Search applicant name or email" value={query} onChange={(event) => { setLoading(true); setPage(1); setQuery(event.target.value); }} /><select aria-label="Filter applications by status" value={status} onChange={(event) => { setLoading(true); setPage(1); setStatus(event.target.value); }}><option value="pending">Pending review</option><option value="approved">Approved</option><option value="rejected">Rejected</option><option value="all">All applications</option></select></div><div className="bo-table-scroll"><table className="bo-table"><thead><tr><th>Applicant</th><th>Contact</th><th>Account</th><th>Submitted</th><th>Review status</th><th /></tr></thead><tbody>{rows.map((row) => <tr key={row.id}><td><strong>{row.first_name} {row.last_name}</strong><small>{row.email}</small></td><td>{row.contact_number || '—'}</td><td>{row.is_verified ? 'Verified' : 'Unverified'} · {row.account_status}</td><td>{dateText(row.applied_at)}</td><td><StatusPill value={row.status} /></td><td><button className="bo-row-action" onClick={() => setSelected(row)}>Review</button></td></tr>)}</tbody></table></div><TableState loading={loading} error={error} empty={!rows.length} emptyText="No seller applications found." /><Pager page={page} perPage={20} total={total} onPage={(next) => { setLoading(true); setPage(next); }} /></section>
    {selected && <div className="bo-modal-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget) setSelected(null); }}><section className="bo-modal" role="dialog" aria-modal="true" aria-labelledby="seller-review-title"><header><div><span className="bo-eyebrow">APPLICATION #{selected.id}</span><h2 id="seller-review-title">{selected.first_name} {selected.last_name}</h2></div><button onClick={() => setSelected(null)} aria-label="Close review">×</button></header><div className="bo-modal-body"><dl className="bo-detail-list"><dt>Email</dt><dd>{selected.email}</dd><dt>Contact</dt><dd>{selected.contact_number || 'Not provided'}</dd>{Boolean(selected.has_id_document) && <><dt>Government ID</dt><dd>{canReviewDecisions ? <a className="bo-row-action" href={`/backend/controllers/AdminController.php?action=seller-id-document&application_id=${selected.id}`} target="_blank" rel="noreferrer">View ID securely</a> : 'Submitted'}</dd></>}<dt>Email verified</dt><dd>{selected.is_verified ? 'Yes' : 'No'}</dd><dt>Account status</dt><dd><StatusPill value={selected.account_status} /></dd><dt>Applied</dt><dd>{dateText(selected.applied_at)}</dd><dt>Decision</dt><dd><StatusPill value={selected.status} /></dd></dl>{selected.notes && <p>Review reason: {selected.notes}</p>}{selected.status === 'pending' && (!selected.is_verified || selected.account_status !== 'active') && <p className="bo-inline-error">Approval requires an active, verified account.</p>}{selected.status === 'pending' && !canReviewDecisions && <p className="bo-info-note">Staff can review applications. Only administrators can approve or reject them.</p>}</div>{selected.status === 'pending' && canReviewDecisions && <footer><button className="bo-button danger" onClick={() => setDecision('rejected')}>Reject</button><button className="bo-button primary" disabled={!selected.is_verified || selected.account_status !== 'active'} onClick={() => setDecision('approved')}>Approve seller</button></footer>}</section></div>}
    {decision && selected && <ConfirmDialog title={decision === 'approved' ? 'Approve seller application?' : 'Reject seller application?'} message={decision === 'approved' ? 'This changes the account role to seller.' : 'The applicant remains a customer and can reapply later.'} reasonRequired={decision === 'rejected'} confirmLabel={decision === 'approved' ? 'Approve application' : 'Reject application'} onClose={() => setDecision(null)} onConfirm={async (reason) => { await reviewSellerApplication({ application_id: selected.id, decision, reason }); setSelected(null); setDecision(null); setLoading(true); setReload((value) => value + 1); }} />}
  </>;
};

const ListingCreator: FC<{ onClose: () => void; onSaved: () => void }> = ({ onClose, onSaved }) => {
  const [form, setForm] = useState({ title: '', author: '', category: '', price: '', condition: 'New', format: 'Physical', description: '', cover_image_path: '', fulfillment_location_id: '' });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [locations, setLocations] = useState<FulfillmentLocation[]>([]);
  const [locationLookupReady, setLocationLookupReady] = useState(false);
  const [locationError, setLocationError] = useState('');

  useEffect(() => {
    let live = true;
    listActiveBookifyLocationsForListing()
      .then((rows) => { if (live) { setLocations(rows); setLocationLookupReady(true); setLocationError(''); } })
      .catch((cause: unknown) => { if (live) { setLocationLookupReady(false); setLocationError(locationErrorMessage(cause, 'Active Bookify locations could not be loaded.')); } });
    return () => { live = false; };
  }, []);

  const set = (key: keyof typeof form, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    setError('');
    try { await createBookifyListing(form); onSaved(); onClose(); }
    catch (cause) { setError(cause instanceof Error ? cause.message : 'Listing could not be created.'); }
    finally { setBusy(false); }
  };

  return <div className="bo-modal-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget && !busy) onClose(); }}>
    <form className="bo-modal bo-modal-wide" role="dialog" aria-modal="true" aria-labelledby="bookify-listing-title" onSubmit={submit}>
      <header><div><span className="bo-eyebrow">BOOKIFY STORE</span><h2 id="bookify-listing-title">Submit a Bookify listing</h2></div><button type="button" onClick={onClose} aria-label="Close dialog">×</button></header>
      <div className="bo-modal-body bo-form-grid">
        <label>Book title<input required maxLength={255} value={form.title} onChange={(event) => set('title', event.target.value)} /></label>
        <label>Author<input required maxLength={255} value={form.author} onChange={(event) => set('author', event.target.value)} /></label>
        <label>Category<input required maxLength={100} value={form.category} onChange={(event) => set('category', event.target.value)} /></label>
        <label>Price (PHP)<input required type="number" min="0.01" step="0.01" value={form.price} onChange={(event) => set('price', event.target.value)} /></label>
        <label>Condition<select value={form.condition} onChange={(event) => set('condition', event.target.value)}><option>New</option><option>Like New</option><option>Very Good</option><option>Good</option><option>Acceptable</option><option>Pre-owned</option></select></label>
        <label>Format<select value={form.format} onChange={(event) => set('format', event.target.value)}><option>Physical</option><option disabled>E-book (private upload not available here)</option></select></label>
        <label className="bo-form-wide">Bookify pickup location<select required={locationLookupReady} value={form.fulfillment_location_id} onChange={(event) => set('fulfillment_location_id', event.target.value)}><option value="">Choose an active Bookify location</option>{locations.map((location) => <option key={location.id} value={location.id}>{location.label} · {location.locality_label}</option>)}</select><small>This address and contact are private and will not appear in the public catalog.</small></label>
        {locationLookupReady && locations.length === 0 && <p className="bo-info-note bo-form-wide">No active Bookify location is configured. Ask an administrator to add one before creating a physical Bookify listing.</p>}
        {locationError && <p className="bo-info-note bo-form-wide">Active Bookify locations could not be loaded: {locationError}. The server will enforce location requirements if Phase 2 is installed.</p>}
        <label className="bo-form-wide">Cover path<input placeholder="/uploads/books/filename.jpg" value={form.cover_image_path} onChange={(event) => set('cover_image_path', event.target.value)} /><small>Optional. Use a local path under /uploads/books. Image upload is not configured.</small></label>
        <label className="bo-form-wide">Description<textarea rows={4} maxLength={10000} value={form.description} onChange={(event) => set('description', event.target.value)} /></label>
        {error && <p className="bo-inline-error bo-form-wide" role="alert">{error}</p>}
      </div>
      <footer><button type="button" className="bo-button secondary" onClick={onClose} disabled={busy}>Cancel</button><button className="bo-button primary" disabled={busy || (locationLookupReady && locations.length === 0)}>{busy ? 'Submitting…' : 'Submit for review'}</button></footer>
    </form>
  </div>;
};
export const ListingsManagement: FC = () => {
  const [rows, setRows] = useState<ManagedListing[]>([]); const [total, setTotal] = useState(0); const [page, setPage] = useState(1); const [status, setStatus] = useState('pending'); const [source, setSource] = useState(''); const [query, setQuery] = useState('');
  const [loading, setLoading] = useState(true); const [error, setError] = useState(''); const [creator, setCreator] = useState(false); const [selected, setSelected] = useState<ManagedListing | null>(null); const [decision, setDecision] = useState<Parameters<typeof reviewListing>[0]['decision'] | null>(null); const [reload, setReload] = useState(0);
  const [details, setDetails] = useState<ListingDetails | null>(null); const [history, setHistory] = useState<ListingReviewHistory[]>([]); const [detailsLoading, setDetailsLoading] = useState(false); const [detailsError, setDetailsError] = useState('');
  useEffect(() => { let live = true; listListings({ page: String(page), per_page: '20', status, source, q: query }).then((result) => { if (live) { setRows(result.listings); setTotal(result.total); setError(''); } }).catch((cause: unknown) => { if (live) setError(cause instanceof Error ? cause.message : 'Could not load listings.'); }).finally(() => { if (live) setLoading(false); }); return () => { live = false; }; }, [page, status, source, query, reload]);
  const selectedId = selected?.id;
  useEffect(() => {
    if (!selectedId) return;
    let live = true;
    getListingDetails(selectedId).then((result) => { if (live) { setDetails(result.listing); setHistory(result.history); } }).catch((cause: unknown) => { if (live) setDetailsError(cause instanceof Error ? cause.message : 'Listing details could not be loaded.'); }).finally(() => { if (live) setDetailsLoading(false); });
    return () => { live = false; };
  }, [selectedId]);
  const decisionCopy: Record<NonNullable<typeof decision>, { title: string; message: string; reason: boolean; label: string }> = {
    approve: { title: 'Approve listing?', message: 'The listing will become visible in the public catalog after approval.', reason: false, label: 'Approve' },
    reject: { title: 'Reject listing?', message: 'The listing will remain hidden. Give the seller a clear reason.', reason: true, label: 'Reject' },
    request_revision: { title: 'Request revisions?', message: 'The listing will remain private until the seller updates and resubmits it.', reason: true, label: 'Request revision' },
    suspend: { title: 'Suspend listing?', message: 'The listing will be hidden from the public catalog.', reason: true, label: 'Suspend' },
    restore: { title: 'Restore listing?', message: 'The listing will return to approved status but remain unpublished until published again.', reason: false, label: 'Restore' },
    publish: { title: 'Publish listing?', message: 'This approved listing will be visible in the public catalog.', reason: false, label: 'Publish' },
    unpublish: { title: 'Unpublish listing?', message: 'This listing will be hidden from the public catalog.', reason: false, label: 'Unpublish' },
  };
  const current = selected && details?.id === selected.id ? details : selected;
  const pending = current && ['pending', 'pending_review'].includes(current.listing_status);
  return <>
    <SectionHeading eyebrow="LISTING MODERATION" title="Book listings" description="Review seller submissions and manage Bookify-created listings." action={<button className="bo-button primary" onClick={() => setCreator(true)}>＋ Bookify listing</button>} />
    <ErrorNotice text={error} />
    <section className="bo-table-panel"><div className="bo-table-toolbar"><input aria-label="Search listings" placeholder="Search title or author" value={query} onChange={(event) => { setLoading(true); setPage(1); setQuery(event.target.value); }} /><select aria-label="Filter listings by status" value={status} onChange={(event) => { setLoading(true); setPage(1); setStatus(event.target.value); }}><option value="pending">Pending review</option><option value="needs_revision">Needs revision</option><option value="approved">Approved</option><option value="rejected">Rejected</option><option value="suspended">Suspended</option><option value="all">All statuses</option></select><select aria-label="Filter listing source" value={source} onChange={(event) => { setLoading(true); setPage(1); setSource(event.target.value); }}><option value="">All sources</option><option value="seller">Seller listings</option><option value="bookify">Bookify listings</option></select></div><div className="bo-table-scroll"><table className="bo-table"><thead><tr><th>Book</th><th>Source</th><th>Category</th><th>Fulfillment</th><th>Price</th><th>Status</th><th>Submitted</th><th /></tr></thead><tbody>{rows.map((row) => <tr key={row.id}><td><strong>{row.title || 'Untitled draft'}</strong><small>{row.author} · {row.format === 'Physical' ? `${row.condition} · ` : ''}{row.format}</small></td><td>{row.source === 'bookify' ? 'Bookify' : `${row.seller_first_name ?? ''} ${row.seller_last_name ?? ''}`}</td><td>{row.category}</td><td>{row.format !== 'Physical' ? 'Not required' : row.fulfillment_location_id ? 'Assigned' : <strong className="text-amber-700 dark:text-amber-300">Unassigned</strong>}</td><td>{money(row.price)}</td><td><StatusPill value={row.listing_status} /></td><td>{dateText(row.submitted_at ?? row.created_at)}</td><td><button className="bo-row-action" onClick={() => { setDetails(null); setHistory([]); setDetailsError(''); setDetailsLoading(true); setSelected(row); }}>Inspect</button></td></tr>)}</tbody></table></div><TableState loading={loading} error={error} empty={!rows.length} emptyText="No listings found for this view." /><Pager page={page} perPage={20} total={total} onPage={(next) => { setLoading(true); setPage(next); }} /></section>
    {creator && <ListingCreator onClose={() => setCreator(false)} onSaved={() => { setLoading(true); setReload((value) => value + 1); }} />}
    {current && <div className="bo-drawer-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget) setSelected(null); }}><aside className="bo-drawer" role="dialog" aria-modal="true" aria-labelledby="listing-drawer-title"><header><div><span className="bo-eyebrow">{current.source === 'bookify' ? 'BOOKIFY STORE LISTING' : 'SELLER SUBMISSION'}</span><h2 id="listing-drawer-title">{current.title || 'Untitled draft'}</h2></div><button onClick={() => setSelected(null)} aria-label="Close details">×</button></header><div className="bo-drawer-content">
      {detailsLoading && <p role="status">Loading listing details…</p>}{detailsError && <p className="bo-inline-error" role="alert">{detailsError}</p>}
      <ListingCover path={current.cover_image_path} title={current.title || 'Book'} />
      {details?.id === current.id && details.media.length > 0 && <div className="bo-drawer-section"><h3>Submitted photos and previews</h3><div className="grid grid-cols-2 gap-2">{details.media.map((media) => <figure key={media.id}><img className="bo-listing-cover" src={media.file_path} alt={`${media.media_type.replaceAll('_', ' ')} for ${current.title}`} /><figcaption>{media.media_type.replaceAll('_', ' ')}</figcaption></figure>)}</div></div>}
      <dl className="bo-detail-list"><dt>Author</dt><dd>{current.author || 'Not provided'}</dd><dt>Publisher</dt><dd>{current.publisher || 'Not provided'}</dd><dt>Category</dt><dd>{current.category || 'Not provided'}</dd><dt>Language</dt><dd>{current.language || 'Not provided'}</dd><dt>ISBN</dt><dd>{current.isbn || 'Not provided'}</dd><dt>Price</dt><dd>{money(current.price)}</dd>{current.format === 'Physical' && <><dt>Condition</dt><dd>{current.condition}</dd><dt>Quantity</dt><dd>{current.stock_quantity ?? '—'}</dd></>}<dt>Format</dt><dd>{current.format}</dd><dt>Availability</dt><dd>{current.availability}</dd><dt>Seller</dt><dd>{current.source === 'bookify' ? 'Bookify' : `${current.seller_first_name ?? ''} ${current.seller_last_name ?? ''}${details?.seller_email ? ` · ${details.seller_email}` : ''}`}</dd><dt>Submitted</dt><dd>{dateText(current.submitted_at ?? current.created_at)}</dd><dt>Moderation</dt><dd><StatusPill value={current.listing_status} /> · {current.publication_status}</dd>{current.format === 'E-book' && <><dt>Private file</dt><dd>{current.has_ebook_file ? `Uploaded (${current.ebook_file_format ?? 'format unknown'})` : 'Not uploaded'}</dd><dt>Rights declaration</dt><dd>{current.ebook_rights_confirmed ? 'Confirmed' : 'Not confirmed'}</dd></>}</dl>
      {current.description && <section className="bo-drawer-section"><h3>Description</h3><p>{current.description}</p></section>}{current.moderation_reason && <section className="bo-drawer-section"><h3>Current reviewer feedback</h3><p>{current.moderation_reason}</p></section>}
      <section className="bo-drawer-section"><h3>Review history</h3>{history.length ? <ol className="space-y-3">{history.map((item, index) => <li key={`${item.action}-${item.created_at}-${index}`}><strong>{item.action.replace('listing.', '').replaceAll('_', ' ')}</strong><div>{item.actor_name} · {dateText(item.created_at)}</div>{item.comments && <p>{item.comments}</p>}</li>)}</ol> : <p>No listing review history recorded yet.</p>}</section>
      <div className="bo-drawer-actions">{pending && <><button className="bo-button danger" onClick={() => setDecision('reject')}>Reject</button>{current.source === 'seller' && <button className="bo-button secondary" onClick={() => setDecision('request_revision')}>Request revision</button>}<button className="bo-button primary" onClick={() => setDecision('approve')}>Approve</button></>}{current.listing_status === 'approved' && <>{current.publication_status === 'published' ? <button className="bo-button danger" onClick={() => setDecision('suspend')}>Suspend</button> : <button className="bo-button primary" onClick={() => setDecision('publish')}>Publish</button>}{current.publication_status === 'published' && <button className="bo-button secondary" onClick={() => setDecision('unpublish')}>Unpublish</button>}</>}{current.listing_status === 'suspended' && <button className="bo-button primary" onClick={() => setDecision('restore')}>Restore</button>}</div>
    </div></aside></div>}
    {decision && current && <ConfirmDialog title={decisionCopy[decision].title} message={decisionCopy[decision].message} reasonRequired={decisionCopy[decision].reason} confirmLabel={decisionCopy[decision].label} onClose={() => setDecision(null)} onConfirm={async (reason) => { await reviewListing({ listing_id: current.id, decision, reason }); setSelected(null); setDetails(null); setDecision(null); setLoading(true); setReload((value) => value + 1); }} />}
  </>;
};

const ListingCover: FC<{ path: string | null; title: string }> = ({ path, title }) => {
  const [failed, setFailed] = useState(false);
  return path && !failed
    ? <img className="bo-listing-cover" src={path} alt={`Cover of ${title}`} onError={() => setFailed(true)} />
    : <div className="bo-cover-missing">{path ? 'Cover image unavailable' : 'No cover image submitted'}</div>;
};
