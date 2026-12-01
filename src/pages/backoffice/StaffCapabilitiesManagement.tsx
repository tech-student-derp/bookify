import { type FC, type FormEvent, useCallback, useEffect, useState } from 'react';
import {
  getStaffCapabilityHistory, grantStaffCapability, listStaffCapabilities, makeRequestKey, revokeStaffCapability,
  type StaffCapabilityCode, type StaffCapabilityEvent, type StaffCapabilityUser,
} from '../../services/deliveryAdminApi';

const CAPABILITIES: { code: StaffCapabilityCode; label: string }[] = [
  { code: 'delivery_driver', label: 'Delivery driver' },
  { code: 'cash_handler', label: 'Cash handler' },
  { code: 'delivery_dispatcher', label: 'Delivery dispatcher' },
];

type PendingCapabilityAction = {
  person: StaffCapabilityUser;
  capability: StaffCapabilityCode;
  capabilityLabel: string;
  mode: 'grant' | 'reactivate' | 'revoke';
  requestKey: string;
};

export const StaffCapabilitiesManagement: FC = () => {
  const [staff, setStaff] = useState<StaffCapabilityUser[]>([]);
  const [historyUser, setHistoryUser] = useState<StaffCapabilityUser | null>(null);
  const [events, setEvents] = useState<StaffCapabilityEvent[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [pendingAction, setPendingAction] = useState<PendingCapabilityAction | null>(null);
  const [reason, setReason] = useState('');
  const [modalError, setModalError] = useState('');

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setStaff((await listStaffCapabilities()).staff);
      setError('');
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not load staff capabilities.');
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    let active = true;
    listStaffCapabilities()
      .then((res) => { if (active) { setStaff(res.staff); setError(''); } })
      .catch((e: unknown) => { if (active) setError(e instanceof Error ? e.message : 'Could not load staff capabilities.'); })
      .finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, []);

  const openHistory = async (person: StaffCapabilityUser) => {
    setHistoryUser(person);
    try {
      setEvents((await getStaffCapabilityHistory(person.id)).events);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not load capability history.');
    }
  };

  const openActionModal = (person: StaffCapabilityUser, cap: { code: StaffCapabilityCode; label: string }, isActive: boolean, hasExisting: boolean) => {
    const mode: PendingCapabilityAction['mode'] = isActive ? 'revoke' : hasExisting ? 'reactivate' : 'grant';
    setPendingAction({
      person,
      capability: cap.code,
      capabilityLabel: cap.label,
      mode,
      requestKey: makeRequestKey(isActive ? 'cap_rev' : 'cap_gr'),
    });
    setReason('');
    setModalError('');
  };

  const closeActionModal = () => {
    if (busy) return;
    setPendingAction(null);
    setReason('');
    setModalError('');
  };

  const submitCapabilityAction = async (event: FormEvent) => {
    event.preventDefault();
    if (!pendingAction || busy) return;
    const trimmedReason = reason.trim();
    if (!trimmedReason) {
      setModalError('Please provide a reason for this capability change.');
      return;
    }
    setBusy(true); setModalError(''); setError(''); setNotice('');
    try {
      const payload = {
        user_id: pendingAction.person.id,
        capability: pendingAction.capability,
        reason: trimmedReason,
        request_key: pendingAction.requestKey,
      };
      const res = pendingAction.mode === 'revoke'
        ? await revokeStaffCapability(payload)
        : await grantStaffCapability(payload);
      setNotice(res.message);
      const affectedUserId = pendingAction.person.id;
      const affectedPerson = pendingAction.person;
      setPendingAction(null);
      setReason('');
      await load();
      if (historyUser?.id === affectedUserId) {
        await openHistory(affectedPerson);
      }
    } catch (e) {
      setModalError(e instanceof Error ? e.message : 'Capability update failed.');
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      <div className="bo-management-heading">
        <div>
          <span className="bo-eyebrow">STAFF PERMISSIONS</span>
          <h1>Staff capabilities</h1>
          <p>Grant, revoke, and audit explicit delivery capabilities on active staff accounts.</p>
        </div>
      </div>

      {error && <div className="bo-alert" role="alert"><strong>Action failed</strong><span>{error}</span></div>}
      {notice && <div className="bo-info-note bo-info-banner" role="status">{notice}</div>}

      <section className="bo-table-panel">
        <div className="bo-table-scroll">
          <table className="bo-table">
            <thead>
              <tr><th>Staff account</th><th>Status</th><th>Driver</th><th>Cash handler</th><th>Dispatcher</th><th /></tr>
            </thead>
            <tbody>
              {staff.map((person) => (
                <tr key={person.id}>
                  <td><strong>{person.first_name} {person.last_name}</strong><small>{person.email}</small></td>
                  <td><span className={`bo-pill ${person.account_status}`}>{person.account_status}</span></td>
                  {CAPABILITIES.map((cap) => {
                    const state = person.capabilities?.[cap.code];
                    const isActive = state?.status === 'active';
                    return (
                      <td key={cap.code}>
                        <span className={`bo-pill ${isActive ? 'approved' : 'inactive'}`}>{state ? state.status : 'none'}</span>{' '}
                        <button
                          type="button"
                          className="bo-row-action"
                          disabled={busy || (!isActive && person.account_status !== 'active')}
                          onClick={() => openActionModal(person, cap, isActive, Boolean(state))}
                        >
                          {isActive ? 'Revoke' : state ? 'Reactivate' : 'Grant'}
                        </button>
                      </td>
                    );
                  })}
                  <td><button type="button" className="bo-row-action" onClick={() => void openHistory(person)}>History</button></td>
                </tr>
              ))}
            </tbody>
          </table>
          {loading && <div className="bo-table-state">Loading staff capabilities…</div>}
          {!loading && !staff.length && <div className="bo-table-state">No staff accounts found.</div>}
        </div>
      </section>

      {historyUser && (
        <section className="bo-panel">
          <header>
            <div>
              <h2>Capability history · {historyUser.first_name} {historyUser.last_name}</h2>
              <p>Append-only administrator grant, revocation, and reactivation trail.</p>
            </div>
            <button type="button" className="bo-row-action" onClick={() => setHistoryUser(null)}>Close</button>
          </header>
          <div className="bo-table-scroll">
            <table className="bo-table">
              <thead><tr><th>When</th><th>Capability</th><th>Event</th><th>Transition</th><th>Admin</th><th>Reason</th></tr></thead>
              <tbody>
                {events.map((ev) => (
                  <tr key={ev.id}>
                    <td>{ev.occurred_at}</td>
                    <td>{ev.capability}</td>
                    <td>{ev.event_type}</td>
                    <td>{ev.previous_status ?? 'none'} -&gt; {ev.new_status}</td>
                    <td>{ev.admin_name}</td>
                    <td>{ev.reason}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            {!events.length && <div className="bo-table-state">No capability events recorded for this staff member.</div>}
          </div>
        </section>
      )}

      {pendingAction && (
        <div
          className="bo-modal-backdrop"
          onMouseDown={(event) => {
            if (event.target === event.currentTarget) closeActionModal();
          }}
        >
          <form className="bo-modal" role="dialog" aria-modal="true" aria-labelledby="cap-modal-title" onSubmit={(e) => void submitCapabilityAction(e)}>
            <header>
              <div>
                <span className="bo-eyebrow">CAPABILITY CHANGE</span>
                <h2 id="cap-modal-title">
                  {pendingAction.mode === 'revoke'
                    ? 'Revoke staff capability'
                    : pendingAction.mode === 'reactivate'
                      ? 'Reactivate staff capability'
                      : 'Grant staff capability'}
                </h2>
              </div>
              <button type="button" onClick={closeActionModal} aria-label="Close dialog" disabled={busy}>×</button>
            </header>
            <div className="bo-modal-body">
              <dl className="bo-detail-list">
                <dt>Staff member</dt>
                <dd>{pendingAction.person.first_name} {pendingAction.person.last_name} ({pendingAction.person.email})</dd>
                <dt>Capability</dt>
                <dd>{pendingAction.capabilityLabel}</dd>
                <dt>Action</dt>
                <dd style={{ textTransform: 'capitalize' }}>{pendingAction.mode}</dd>
              </dl>
              <label>
                Reason
                <textarea
                  rows={3}
                  required
                  maxLength={1000}
                  value={reason}
                  onChange={(event) => setReason(event.target.value)}
                  placeholder="Enter operational reason for this capability change"
                  disabled={busy}
                  autoFocus
                />
              </label>
              {modalError && <p className="bo-inline-error" role="alert">{modalError}</p>}
            </div>
            <footer>
              <button type="button" className="bo-button secondary" onClick={closeActionModal} disabled={busy}>Cancel</button>
              <button
                type="submit"
                className={`bo-button ${pendingAction.mode === 'revoke' ? 'danger' : 'primary'}`}
                disabled={busy}
              >
                {busy
                  ? 'Saving…'
                  : pendingAction.mode === 'revoke'
                    ? 'Revoke capability'
                    : pendingAction.mode === 'reactivate'
                      ? 'Reactivate capability'
                      : 'Grant capability'}
              </button>
            </footer>
          </form>
        </div>
      )}
    </>
  );
};

export default StaffCapabilitiesManagement;
