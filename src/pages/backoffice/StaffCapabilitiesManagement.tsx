import { type FC, useCallback, useEffect, useState } from 'react';
import {
  getStaffCapabilityHistory, grantStaffCapability, listStaffCapabilities, makeRequestKey, revokeStaffCapability,
  type StaffCapabilityCode, type StaffCapabilityEvent, type StaffCapabilityUser,
} from '../../services/deliveryAdminApi';

const CAPABILITIES: { code: StaffCapabilityCode; label: string }[] = [
  { code: 'delivery_driver', label: 'Delivery driver' },
  { code: 'cash_handler', label: 'Cash handler' },
  { code: 'delivery_dispatcher', label: 'Delivery dispatcher' },
];

export const StaffCapabilitiesManagement: FC = () => {
  const [staff, setStaff] = useState<StaffCapabilityUser[]>([]);
  const [historyUser, setHistoryUser] = useState<StaffCapabilityUser | null>(null);
  const [events, setEvents] = useState<StaffCapabilityEvent[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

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

  const toggleCapability = async (person: StaffCapabilityUser, cap: StaffCapabilityCode, isActive: boolean) => {
    const actionLabel = isActive ? `revoke ${cap}` : `grant ${cap}`;
    const reason = window.prompt(`Reason to ${actionLabel} for ${person.first_name} ${person.last_name}:`);
    if (!reason || !reason.trim()) return;
    setBusy(true); setError(''); setNotice('');
    try {
      const payload = {
        user_id: person.id,
        capability: cap,
        reason: reason.trim(),
        request_key: makeRequestKey(isActive ? 'cap_rev' : 'cap_gr'),
      };
      const res = isActive ? await revokeStaffCapability(payload) : await grantStaffCapability(payload);
      setNotice(res.message);
      await load();
      if (historyUser?.id === person.id) {
        await openHistory(person);
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Capability update failed.');
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      <div className="bo-management-heading">
        <div>
          <span className="bo-eyebrow">ADMINISTRATION · PHASE 2.5</span>
          <h1>Delivery staff capabilities</h1>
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
                          onClick={() => void toggleCapability(person, cap.code, isActive)}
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
    </>
  );
};

export default StaffCapabilitiesManagement;
