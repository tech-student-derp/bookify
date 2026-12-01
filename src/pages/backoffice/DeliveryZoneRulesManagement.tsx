import { type FC, type FormEvent, useCallback, useEffect, useState } from 'react';
import {
  addDeliveryPairOverride, createDeliveryRuleset, getDeliveryRuleset, listDeliveryRulesets, makeRequestKey,
  removeDeliveryPairOverride, searchDeliveryLocalities, setDeliveryZoneRate, transitionDeliveryRuleset,
  type DeliveryZoneCode, type DeliveryZonePairOverride, type DeliveryZoneRate, type DeliveryZoneRulesetEvent,
  type DeliveryZoneRulesetSummary, type LocalitySearchOption, type PsgcDatasetOption,
} from '../../services/deliveryAdminApi';

const ZONES: { code: DeliveryZoneCode; label: string }[] = [
  { code: 'nearby', label: 'Nearby (same city/municipality)' },
  { code: 'same_region', label: 'Same region' },
  { code: 'other_regions', label: 'Other regions' },
  { code: 'inter_island_distant', label: 'Inter-island / distant override' },
];

const money = (v: string | number) => new Intl.NumberFormat('en-PH', { style: 'currency', currency: 'PHP' }).format(Number(v));

export const DeliveryZoneRulesManagement: FC = () => {
  const [rulesets, setRulesets] = useState<DeliveryZoneRulesetSummary[]>([]);
  const [datasets, setDatasets] = useState<PsgcDatasetOption[]>([]);
  const [selectedId, setSelectedId] = useState<number | null>(null);
  const [detail, setDetail] = useState<{
    ruleset: DeliveryZoneRulesetSummary & { reviewed_by: number | null };
    rates: DeliveryZoneRate[];
    overrides: DeliveryZonePairOverride[];
    events: DeliveryZoneRulesetEvent[];
  } | null>(null);

  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  // Create draft form
  const [versionCode, setVersionCode] = useState('');
  const [datasetId, setDatasetId] = useState<number | ''>('');
  const [createReason, setCreateReason] = useState('');

  // Rate form
  const [rateZone, setRateZone] = useState<DeliveryZoneCode>('nearby');
  const [rateFee, setRateFee] = useState('');
  const [rateReason, setRateReason] = useState('');

  // Override search & form
  const [origQuery, setOrigQuery] = useState('');
  const [destQuery, setDestQuery] = useState('');
  const [origOptions, setOrigOptions] = useState<LocalitySearchOption[]>([]);
  const [destOptions, setDestOptions] = useState<LocalitySearchOption[]>([]);
  const [originId, setOriginId] = useState<number | ''>('');
  const [destId, setDestId] = useState<number | ''>('');
  const [overrideRationale, setOverrideRationale] = useState('');

  // Transition form
  const [transitionReason, setTransitionReason] = useState('');

  // Pair override removal modal
  const [pendingRemoval, setPendingRemoval] = useState<{ override: DeliveryZonePairOverride; requestKey: string } | null>(null);
  const [removalReason, setRemovalReason] = useState('');
  const [removalError, setRemovalError] = useState('');

  const loadList = useCallback(async () => {
    setLoading(true);
    try {
      const res = await listDeliveryRulesets();
      setRulesets(res.rulesets);
      setDatasets(res.psgc_datasets);
      if (res.psgc_datasets.length > 0 && datasetId === '') {
        setDatasetId(res.psgc_datasets[0].id);
      }
      setError('');
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not load delivery zone rulesets.');
    } finally {
      setLoading(false);
    }
  }, [datasetId]);

  const loadDetail = useCallback(async (id: number) => {
    try {
      const res = await getDeliveryRuleset(id);
      setDetail(res);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not load ruleset details.');
    }
  }, []);

  useEffect(() => {
    let active = true;
    listDeliveryRulesets()
      .then((res) => {
        if (!active) return;
        setRulesets(res.rulesets);
        setDatasets(res.psgc_datasets);
        setDatasetId((cur) => (cur === '' && res.psgc_datasets.length > 0 ? res.psgc_datasets[0].id : cur));
        setError('');
      })
      .catch((e: unknown) => {
        if (active) setError(e instanceof Error ? e.message : 'Could not load delivery zone rulesets.');
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => { active = false; };
  }, []);

  useEffect(() => {
    if (selectedId === null) return;
    let active = true;
    getDeliveryRuleset(selectedId)
      .then((res) => { if (active) setDetail(res); })
      .catch((e: unknown) => { if (active) setError(e instanceof Error ? e.message : 'Could not load ruleset details.'); });
    return () => { active = false; };
  }, [selectedId]);

  const handleCreate = async (e: FormEvent) => {
    e.preventDefault();
    if (!datasetId) return;
    setBusy(true); setError(''); setNotice('');
    try {
      const res = await createDeliveryRuleset({
        version_code: versionCode.trim(),
        psgc_dataset_version_id: Number(datasetId),
        reason: createReason.trim(),
        request_key: makeRequestKey('rs_create'),
      });
      setVersionCode(''); setCreateReason('');
      setNotice('Draft ruleset created.');
      await loadList();
      setSelectedId(res.ruleset_id);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Could not create ruleset.');
    } finally { setBusy(false); }
  };

  const handleSaveRate = async (e: FormEvent) => {
    e.preventDefault();
    if (!detail) return;
    setBusy(true); setError(''); setNotice('');
    try {
      const res = await setDeliveryZoneRate({
        rule_set_id: detail.ruleset.id,
        zone_code: rateZone,
        fee: rateFee.trim(),
        reason: rateReason.trim(),
        request_key: makeRequestKey('rs_rate'),
      });
      setRateFee(''); setRateReason('');
      setNotice(res.review_invalidated ? 'Rate saved. Prior ruleset review was invalidated and must be re-reviewed.' : 'Rate saved.');
      await Promise.all([loadList(), loadDetail(detail.ruleset.id)]);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Could not save zone rate.');
    } finally { setBusy(false); }
  };

  const searchOrig = async (q: string) => {
    setOrigQuery(q);
    if (!detail) return;
    try { setOrigOptions((await searchDeliveryLocalities(detail.ruleset.psgc_dataset_version_id, q)).localities); }
    catch { /* ignore search noise */ }
  };

  const searchDest = async (q: string) => {
    setDestQuery(q);
    if (!detail) return;
    try { setDestOptions((await searchDeliveryLocalities(detail.ruleset.psgc_dataset_version_id, q)).localities); }
    catch { /* ignore search noise */ }
  };

  const handleAddOverride = async (e: FormEvent) => {
    e.preventDefault();
    if (!detail || !originId || !destId) return;
    setBusy(true); setError(''); setNotice('');
    try {
      const res = await addDeliveryPairOverride({
        rule_set_id: detail.ruleset.id,
        origin_locality_entity_id: Number(originId),
        destination_locality_entity_id: Number(destId),
        rationale: overrideRationale.trim(),
        request_key: makeRequestKey('rs_ovr_add'),
      });
      setOriginId(''); setDestId(''); setOverrideRationale('');
      setNotice(res.review_invalidated ? 'Pair override added. Prior review was invalidated.' : 'Pair override added.');
      await Promise.all([loadList(), loadDetail(detail.ruleset.id)]);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Could not add pair override.');
    } finally { setBusy(false); }
  };

  const openRemoveOverrideModal = (ovr: DeliveryZonePairOverride) => {
    setPendingRemoval({ override: ovr, requestKey: makeRequestKey('rs_ovr_del') });
    setRemovalReason('');
    setRemovalError('');
  };

  const closeRemoveOverrideModal = () => {
    if (busy) return;
    setPendingRemoval(null);
    setRemovalReason('');
    setRemovalError('');
  };

  const handleRemoveOverride = async (e: FormEvent) => {
    e.preventDefault();
    if (!detail || !pendingRemoval || busy) return;
    const trimmed = removalReason.trim();
    if (!trimmed) {
      setRemovalError('Please provide a reason for removing this pair override.');
      return;
    }
    setBusy(true); setRemovalError(''); setError(''); setNotice('');
    try {
      const res = await removeDeliveryPairOverride({
        rule_set_id: detail.ruleset.id,
        origin_locality_entity_id: pendingRemoval.override.origin_locality_entity_id,
        destination_locality_entity_id: pendingRemoval.override.destination_locality_entity_id,
        reason: trimmed,
        request_key: pendingRemoval.requestKey,
      });
      setPendingRemoval(null);
      setRemovalReason('');
      setNotice(res.review_invalidated ? 'Pair override removed. Prior review was invalidated.' : 'Pair override removed.');
      await Promise.all([loadList(), loadDetail(detail.ruleset.id)]);
    } catch (err) {
      setRemovalError(err instanceof Error ? err.message : 'Could not remove pair override.');
    } finally { setBusy(false); }
  };

  const handleTransition = async (target: 'reviewed' | 'approved' | 'active' | 'retired') => {
    if (!detail) return;
    if (!transitionReason.trim()) { setError('Enter a reason for this ruleset transition.'); return; }
    setBusy(true); setError(''); setNotice('');
    try {
      const res = await transitionDeliveryRuleset({
        rule_set_id: detail.ruleset.id,
        target_status: target,
        reason: transitionReason.trim(),
        request_key: makeRequestKey(`rs_${target}`),
      });
      setTransitionReason('');
      setNotice(res.message);
      await Promise.all([loadList(), loadDetail(detail.ruleset.id)]);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Ruleset transition failed.');
    } finally { setBusy(false); }
  };

  return (
    <>
      <div className="bo-management-heading">
        <div>
          <span className="bo-eyebrow">DELIVERY CONFIGURATION</span>
          <h1>Delivery zone rulesets</h1>
          <p>Create, review, approve, and activate versioned delivery zone rates and directional inter-island overrides.</p>
        </div>
      </div>

      {error && <div className="bo-alert" role="alert"><strong>Action failed</strong><span>{error}</span></div>}
      {notice && <div className="bo-info-note bo-info-banner" role="status">{notice}</div>}

      <section className="bo-panel">
        <header><div><h2>Create draft ruleset</h2><p>Rates are never auto-seeded; configure all 4 zone rates before approval.</p></div></header>
        <form className="bo-form-grid" onSubmit={(e) => void handleCreate(e)}>
          <label>Version code<input required maxLength={40} placeholder="v2026.12.01" value={versionCode} onChange={(e) => setVersionCode(e.target.value)} /></label>
          <label>PSGC dataset
            <select value={datasetId} onChange={(e) => setDatasetId(Number(e.target.value))} required>
              {datasets.map((d) => <option key={d.id} value={d.id}>{d.edition_code} ({d.status})</option>)}
            </select>
          </label>
          <label>Reason<input required maxLength={1000} placeholder="Initial draft for reviewed pricing" value={createReason} onChange={(e) => setCreateReason(e.target.value)} /></label>
          <div><button className="bo-button primary" type="submit" disabled={busy || !datasets.length}>Create draft</button></div>
        </form>
      </section>

      <section className="bo-table-panel">
        <div className="bo-table-scroll">
          <table className="bo-table">
            <thead>
              <tr><th>Version</th><th>PSGC Edition</th><th>Status</th><th>Rates</th><th>Overrides</th><th>Reviewed</th><th /></tr>
            </thead>
            <tbody>
              {rulesets.map((r) => (
                <tr key={r.id}>
                  <td><strong>{r.version_code}</strong> {r.active_slot === 1 && <span className="bo-pill approved">active</span>}</td>
                  <td>{r.psgc_edition_code}</td>
                  <td><span className={`bo-pill ${r.status}`}>{r.status}</span></td>
                  <td>{r.rate_count}/4</td>
                  <td>{r.override_count}</td>
                  <td>{r.reviewed_at ? 'Yes' : 'No'}</td>
                  <td><button type="button" className="bo-row-action" onClick={() => setSelectedId(r.id)}>Manage</button></td>
                </tr>
              ))}
            </tbody>
          </table>
          {loading && <div className="bo-table-state">Loading rulesets…</div>}
          {!loading && !rulesets.length && <div className="bo-table-state">No delivery zone rulesets created yet.</div>}
        </div>
      </section>

      {detail && (
        <section className="bo-panel">
          <header>
            <div>
              <h2>Ruleset {detail.ruleset.version_code} ({detail.ruleset.status})</h2>
              <p>PSGC {detail.ruleset.psgc_edition_code} · {detail.ruleset.reviewed_at ? `Reviewed at ${detail.ruleset.reviewed_at}` : 'Not reviewed (or invalidated by edit)'}</p>
            </div>
          </header>

          <h3>Zone rates ({detail.rates.length}/4)</h3>
          <div className="bo-table-scroll">
            <table className="bo-table">
              <thead><tr><th>Zone</th><th>Fee</th><th>Recorded</th></tr></thead>
              <tbody>
                {detail.rates.map((rt) => (
                  <tr key={rt.zone_code}><td>{rt.zone_code}</td><td>{money(rt.fee)}</td><td>{rt.created_at}</td></tr>
                ))}
              </tbody>
            </table>
          </div>

          {detail.ruleset.status === 'draft' && (
            <form className="bo-form-grid" onSubmit={(e) => void handleSaveRate(e)}>
              <label>Zone
                <select value={rateZone} onChange={(e) => setRateZone(e.target.value as DeliveryZoneCode)}>
                  {ZONES.map((z) => <option key={z.code} value={z.code}>{z.label}</option>)}
                </select>
              </label>
              <label>Fee (PHP)<input required placeholder="50.00" value={rateFee} onChange={(e) => setRateFee(e.target.value)} /></label>
              <label>Reason<input required maxLength={1000} value={rateReason} onChange={(e) => setRateReason(e.target.value)} /></label>
              <div><button className="bo-button primary" type="submit" disabled={busy}>Save zone rate</button></div>
            </form>
          )}

          <h3>Directional pair overrides ({detail.overrides.length})</h3>
          <div className="bo-table-scroll">
            <table className="bo-table">
              <thead><tr><th>Origin</th><th>Destination</th><th>Zone</th><th>Rationale</th><th /></tr></thead>
              <tbody>
                {detail.overrides.map((o) => (
                  <tr key={`${o.origin_locality_entity_id}-${o.destination_locality_entity_id}`}>
                    <td>{o.origin_name} ({o.origin_code})</td>
                    <td>{o.destination_name} ({o.destination_code})</td>
                    <td>{o.zone_code}</td>
                    <td>{o.rationale}</td>
                    <td>{detail.ruleset.status === 'draft' && <button type="button" className="bo-row-action" disabled={busy} onClick={() => openRemoveOverrideModal(o)}>Remove</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          {detail.ruleset.status === 'draft' && (
            <form className="bo-form-grid" onSubmit={(e) => void handleAddOverride(e)}>
              <label>Search origin city
                <input placeholder="Type city name or PSGC" value={origQuery} onChange={(e) => void searchOrig(e.target.value)} />
                <select value={originId} onChange={(e) => setOriginId(Number(e.target.value))} required>
                  <option value="">Select origin</option>
                  {origOptions.map((l) => <option key={l.entity_id} value={l.entity_id}>{l.name} ({l.psgc_code})</option>)}
                </select>
              </label>
              <label>Search destination city
                <input placeholder="Type city name or PSGC" value={destQuery} onChange={(e) => void searchDest(e.target.value)} />
                <select value={destId} onChange={(e) => setDestId(Number(e.target.value))} required>
                  <option value="">Select destination</option>
                  {destOptions.map((l) => <option key={l.entity_id} value={l.entity_id}>{l.name} ({l.psgc_code})</option>)}
                </select>
              </label>
              <label>Rationale<input required maxLength={1000} value={overrideRationale} onChange={(e) => setOverrideRationale(e.target.value)} /></label>
              <div><button className="bo-button primary" type="submit" disabled={busy}>Add inter-island override</button></div>
            </form>
          )}

          <h3>Lifecycle actions</h3>
          <div className="bo-form-grid">
            <label>Transition reason<input maxLength={1000} value={transitionReason} onChange={(e) => setTransitionReason(e.target.value)} placeholder="Required for review, approve, activate, or retire" /></label>
          </div>
          <div className="bo-inline-actions">
            {detail.ruleset.status === 'draft' && <button type="button" className="bo-button secondary" disabled={busy} onClick={() => void handleTransition('reviewed')}>Mark reviewed</button>}
            {detail.ruleset.status === 'draft' && <button type="button" className="bo-button primary" disabled={busy || !detail.ruleset.reviewed_at || detail.rates.length !== 4} onClick={() => void handleTransition('approved')}>Approve ruleset</button>}
            {detail.ruleset.status === 'approved' && <button type="button" className="bo-button primary" disabled={busy} onClick={() => void handleTransition('active')}>Activate ruleset</button>}
            {(detail.ruleset.status === 'approved' || detail.ruleset.status === 'active') && <button type="button" className="bo-button secondary" disabled={busy} onClick={() => void handleTransition('retired')}>Retire ruleset</button>}
          </div>

          <h3>Audit event history</h3>
          <div className="bo-table-scroll">
            <table className="bo-table">
              <thead><tr><th>When</th><th>Event</th><th>Key</th><th>From -&gt; To</th><th>Admin</th><th>Reason</th></tr></thead>
              <tbody>
                {detail.events.map((ev) => (
                  <tr key={ev.id}>
                    <td>{ev.occurred_at}</td>
                    <td>{ev.event_type}</td>
                    <td>{ev.change_key}</td>
                    <td>{ev.previous_value ?? '—'} -&gt; {ev.new_value}</td>
                    <td>{ev.admin_name}</td>
                    <td>{ev.reason}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>
      )}

      {pendingRemoval && (
        <div
          className="bo-modal-backdrop"
          onMouseDown={(event) => {
            if (event.target === event.currentTarget) closeRemoveOverrideModal();
          }}
        >
          <form className="bo-modal" role="dialog" aria-modal="true" aria-labelledby="remove-ovr-title" onSubmit={(e) => void handleRemoveOverride(e)}>
            <header>
              <div>
                <span className="bo-eyebrow">PAIR OVERRIDE</span>
                <h2 id="remove-ovr-title">Remove inter-island override</h2>
              </div>
              <button type="button" onClick={closeRemoveOverrideModal} aria-label="Close dialog" disabled={busy}>×</button>
            </header>
            <div className="bo-modal-body">
              <dl className="bo-detail-list">
                <dt>Origin</dt>
                <dd>{pendingRemoval.override.origin_name} ({pendingRemoval.override.origin_code})</dd>
                <dt>Destination</dt>
                <dd>{pendingRemoval.override.destination_name} ({pendingRemoval.override.destination_code})</dd>
              </dl>
              <label>
                Reason
                <textarea
                  rows={3}
                  required
                  maxLength={1000}
                  value={removalReason}
                  onChange={(event) => setRemovalReason(event.target.value)}
                  placeholder="Enter reason for removing this directional override"
                  disabled={busy}
                  autoFocus
                />
              </label>
              {removalError && <p className="bo-inline-error" role="alert">{removalError}</p>}
            </div>
            <footer>
              <button type="button" className="bo-button secondary" onClick={closeRemoveOverrideModal} disabled={busy}>Cancel</button>
              <button type="submit" className="bo-button danger" disabled={busy}>
                {busy ? 'Removing…' : 'Remove override'}
              </button>
            </footer>
          </form>
        </div>
      )}
    </>
  );
};

export default DeliveryZoneRulesManagement;
