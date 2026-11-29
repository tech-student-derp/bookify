import { type FC, type FormEvent, useEffect, useState } from 'react';
import {
  getLocalityOptions,
  listBookifyLocations,
  locationErrorMessage,
  saveBookifyLocation,
  setLocationStatus,
  type FulfillmentLocation,
  type FulfillmentLocationInput,
  type LocalityOption,
} from '../../services/fulfillmentLocationApi';

const emptyForm: FulfillmentLocationInput = {
  label: '', street_address: '', region_code: '', province_code: '', special_area_code: '',
  locality_code: '', barangay_code: '', postal_code: '', pickup_contact_name: '', pickup_contact_number: '',
};

const FulfillmentLocationsManagement: FC<{ canManage: boolean }> = ({ canManage }) => {
  const [locations, setLocations] = useState<FulfillmentLocation[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [editor, setEditor] = useState<FulfillmentLocation | 'new' | null>(null);
  const [reload, setReload] = useState(0);
  const [busyId, setBusyId] = useState<number | null>(null);

  useEffect(() => {
    let alive = true;
    listBookifyLocations(!canManage)
      .then((rows) => { if (alive) { setLocations(rows); setError(''); } })
      .catch((cause: unknown) => { if (alive) setError(locationErrorMessage(cause, 'Bookify locations could not be loaded.')); })
      .finally(() => { if (alive) setLoading(false); });
    return () => { alive = false; };
  }, [canManage, reload]);

  const changeStatus = async (location: FulfillmentLocation) => {
    setBusyId(location.id); setLoading(true); setError(''); setNotice('');
    try {
      const status = location.status === 'active' ? 'inactive' : 'active';
      await setLocationStatus('bookify', location.id, status);
      setNotice(`Bookify location ${status === 'active' ? 'activated' : 'deactivated'}.`);
      setReload((value) => value + 1);
    } catch (cause) { setError(locationErrorMessage(cause, 'Location status could not be changed.')); }
    finally { setBusyId(null); }
  };

  return <>
    <div className="bo-management-heading">
      <div><span className="bo-eyebrow">BOOKIFY FULFILLMENT</span><h1>Bookify locations</h1><p>{canManage ? 'Configure Bookify pickup locations and see the listings assigned to each one.' : 'View active Bookify pickup locations. Staff can select these when creating physical Bookify listings.'}</p></div>
      {canManage && <button className="bo-button primary" onClick={() => setEditor('new')}>＋ Add location</button>}
    </div>
    {notice && <p role="status" className="mb-4 rounded-xl border border-emerald-500/30 bg-emerald-500/10 px-4 py-3 text-sm text-emerald-800 dark:text-emerald-200">{notice}</p>}
    {error && <div className="bo-alert mb-4" role="alert"><strong>Request failed</strong><span>{error}</span></div>}
    {loading ? <div className="bo-table-state" role="status">Loading Bookify locations…</div> : locations.length === 0 ? <div className="bo-table-state">{canManage ? 'No Bookify pickup locations have been configured yet.' : 'There are no active Bookify pickup locations. Ask an administrator to configure one.'}</div> : <div className="grid gap-4 xl:grid-cols-2">
      {locations.map((location) => <article key={location.id} className="bo-table-panel p-5">
        <div className="flex flex-wrap items-start justify-between gap-3"><div><div className="flex flex-wrap items-center gap-2"><h2 className="text-lg font-semibold">{location.label}</h2><span className={`bo-pill ${location.status}`}>{location.status}</span></div><p className="mt-1 text-sm text-[var(--text-muted)]">{location.locality_label}</p></div>
          {canManage && <div className="flex gap-2"><button className="bo-button secondary" onClick={() => setEditor(location)}>Edit</button><button disabled={busyId === location.id} className="bo-button secondary" onClick={() => void changeStatus(location)}>{busyId === location.id ? 'Saving…' : location.status === 'active' ? 'Deactivate' : 'Activate'}</button></div>}
        </div>
        {canManage && location.locality_is_active === false && <p className="mt-3 rounded-lg bg-amber-500/10 px-3 py-2 text-xs leading-5 text-amber-800 dark:text-amber-200">This locality is not in the active reviewed PSGC edition. Edit it and choose a current locality before assigning this location to a listing.</p>}
        {canManage && <>
          <p className="mt-3 text-sm text-[var(--text-muted)]">{location.street_address}{location.postal_code ? ` · ${location.postal_code}` : ''}</p>
          <p className="mt-1 text-xs text-[var(--text-muted)]">Pickup contact: {location.pickup_contact_name} · {location.pickup_contact_number}</p>
          <div className="mt-5 border-t border-[var(--border)] pt-4"><div className="flex flex-wrap items-center justify-between gap-2"><h3 className="text-xs font-semibold uppercase tracking-wider text-[var(--text-muted)]">Listings using this location</h3><span className="text-xs text-[var(--text-muted)]">{location.active_listing_count ?? 0} active · {location.listing_count ?? 0} total</span></div>
            {location.listings?.length ? <ul className="mt-3 space-y-2">{location.listings.map((listing) => <li key={listing.id} className="flex flex-wrap justify-between gap-2 text-sm"><span>{listing.title}</span><span className="text-xs text-[var(--text-muted)]">{listing.format} · {listing.listing_status.replaceAll('_', ' ')}</span></li>)}</ul> : <p className="mt-3 text-sm text-[var(--text-muted)]">No listings are assigned.</p>}
          </div>
        </>}
      </article>)}
    </div>}
    {editor && canManage && <BookifyLocationEditor location={editor === 'new' ? null : editor} onClose={() => setEditor(null)} onSaved={() => { setEditor(null); setReload((value) => value + 1); }} />}
  </>;
};

const BookifyLocationEditor: FC<{ location: FulfillmentLocation | null; onClose: () => void; onSaved: () => void }> = ({ location, onClose, onSaved }) => {
  const [form, setForm] = useState<FulfillmentLocationInput>(() => location ? {
    ...emptyForm, label: location.label, street_address: location.street_address ?? '',
    region_code: location.region_code ?? '', province_code: location.province_code ?? '', special_area_code: location.special_area_code ?? '',
    locality_code: location.locality_code ?? '', barangay_code: location.barangay_code ?? '', postal_code: location.postal_code ?? '',
    pickup_contact_name: location.pickup_contact_name ?? '', pickup_contact_number: location.pickup_contact_number ?? '',
  } : { ...emptyForm });
  const [regions, setRegions] = useState<LocalityOption[]>([]);
  const [provinces, setProvinces] = useState<LocalityOption[]>([]);
  const [specialAreas, setSpecialAreas] = useState<LocalityOption[]>([]);
  const [regionCities, setRegionCities] = useState<LocalityOption[]>([]);
  const [nestedCities, setNestedCities] = useState<LocalityOption[]>([]);
  const [barangays, setBarangays] = useState<LocalityOption[]>([]);
  const [error, setError] = useState('');
  const [placeError, setPlaceError] = useState('');
  const [loadingPlaces, setLoadingPlaces] = useState(true);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    let alive = true;
    getLocalityOptions('regions').then((rows) => { if (alive) setRegions(rows); })
      .catch((cause: unknown) => { if (alive) setPlaceError(locationErrorMessage(cause, 'PSGC regions could not be loaded.')); })
      .finally(() => { if (alive) setLoadingPlaces(false); });
    return () => { alive = false; };
  }, []);
  useEffect(() => {
    let alive = true;
    if (!form.region_code) return;
    Promise.all([getLocalityOptions('provinces', form.region_code), getLocalityOptions('special-areas', form.region_code), getLocalityOptions('cities', form.region_code)])
      .then(([provinceRows, areaRows, cityRows]) => { if (alive) { setProvinces(provinceRows); setSpecialAreas(areaRows); setRegionCities(cityRows); } })
      .catch((cause: unknown) => { if (alive) setPlaceError(locationErrorMessage(cause, 'Localities for this region could not be loaded.')); });
    return () => { alive = false; };
  }, [form.region_code]);
  useEffect(() => {
    let alive = true;
    const parent = form.special_area_code || form.province_code;
    if (!parent) return;
    getLocalityOptions('cities', parent).then((rows) => { if (alive) setNestedCities(rows); })
      .catch((cause: unknown) => { if (alive) setPlaceError(locationErrorMessage(cause, 'Cities and municipalities could not be loaded.')); });
    return () => { alive = false; };
  }, [form.special_area_code, form.province_code]);
  useEffect(() => {
    let alive = true;
    if (!form.locality_code) return;
    getLocalityOptions('barangays', form.locality_code).then((rows) => { if (alive) setBarangays(rows); })
      .catch((cause: unknown) => { if (alive) setPlaceError(locationErrorMessage(cause, 'Barangays could not be loaded.')); });
    return () => { alive = false; };
  }, [form.locality_code]);

  const set = (field: keyof FulfillmentLocationInput, value: string) => setForm((current) => ({ ...current, [field]: value }));
  const chooseCity = (code: string) => {
    const isNested = nestedCities.some((row) => row.code === code);
    setForm((current) => ({ ...current, locality_code: code, barangay_code: '', ...(!isNested ? { province_code: '', special_area_code: '' } : {}) }));
  };
  const submit = async (event: FormEvent) => {
    event.preventDefault(); setSaving(true); setError('');
    try { await saveBookifyLocation(form, location?.id); onSaved(); }
    catch (cause) { setError(locationErrorMessage(cause, 'Bookify pickup location could not be saved.')); }
    finally { setSaving(false); }
  };
  const inputClass = 'mt-1.5 block w-full rounded-xl border border-[var(--border)] bg-[var(--bg)] px-3 py-2.5 text-sm font-normal text-[var(--text)] outline-none focus:border-[var(--accent)]';

  return <div className="bo-modal-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget && !saving) onClose(); }}><form onSubmit={submit} className="bo-modal bo-modal-wide" role="dialog" aria-modal="true" aria-labelledby="bookify-location-title">
    <header><div><span className="bo-eyebrow">BOOKIFY-OWNED PICKUP POINT</span><h2 id="bookify-location-title">{location ? 'Edit location' : 'Add location'}</h2></div><button type="button" onClick={onClose} disabled={saving} aria-label="Close form">×</button></header>
    <div className="bo-modal-body bo-form-grid">
      <label>Location label<input required maxLength={120} value={form.label} onChange={(event) => set('label', event.target.value)} className={inputClass} /></label>
      <label className="bo-form-wide">Street address<input required maxLength={255} value={form.street_address} onChange={(event) => set('street_address', event.target.value)} className={inputClass} /></label>
      <label>Region<select required value={form.region_code} onChange={(event) => { setProvinces([]); setSpecialAreas([]); setRegionCities([]); setNestedCities([]); setBarangays([]); setPlaceError(''); setForm((current) => ({ ...current, region_code: event.target.value, province_code: '', special_area_code: '', locality_code: '', barangay_code: '' })); }} className={inputClass}><option value="">Choose region</option>{regions.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
      <label>Province <span className="font-normal">(if applicable)</span><select value={form.province_code} disabled={!form.region_code || !provinces.length} onChange={(event) => { setNestedCities([]); setBarangays([]); setPlaceError(''); setForm((current) => ({ ...current, province_code: event.target.value, special_area_code: '', locality_code: '', barangay_code: '' })); }} className={inputClass}><option value="">Direct region city or special area</option>{provinces.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
      <label className="bo-form-wide">PSA special area <span className="font-normal">(if applicable)</span><select value={form.special_area_code} disabled={!form.region_code || !specialAreas.length} onChange={(event) => { setNestedCities([]); setBarangays([]); setPlaceError(''); setForm((current) => ({ ...current, special_area_code: event.target.value, province_code: '', locality_code: '', barangay_code: '' })); }} className={inputClass}><option value="">No special area selected</option>{specialAreas.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
      <label>City / municipality<select required value={form.locality_code} disabled={!form.region_code || loadingPlaces} onChange={(event) => { setBarangays([]); setPlaceError(''); chooseCity(event.target.value); }} className={inputClass}><option value="">Choose city or municipality</option>{regionCities.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}{nestedCities.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
      <label>Barangay <span className="font-normal">(optional)</span><select value={form.barangay_code} disabled={!form.locality_code || !barangays.length} onChange={(event) => set('barangay_code', event.target.value)} className={inputClass}><option value="">No barangay selected</option>{barangays.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
      <label>Postal code <span className="font-normal">(optional)</span><input inputMode="numeric" maxLength={4} pattern="[0-9]{4}" value={form.postal_code} onChange={(event) => set('postal_code', event.target.value)} className={inputClass} /></label>
      <label>Pickup contact name<input required maxLength={160} value={form.pickup_contact_name} onChange={(event) => set('pickup_contact_name', event.target.value)} className={inputClass} /></label>
      <label>Pickup contact number<input required maxLength={20} inputMode="tel" value={form.pickup_contact_number} onChange={(event) => set('pickup_contact_number', event.target.value)} className={inputClass} placeholder="09171234567" /></label>
      {placeError && <p role="alert" className="bo-inline-error bo-form-wide">{placeError}</p>}
      {error && <p role="alert" className="bo-inline-error bo-form-wide">{error}</p>}
    </div>
    <footer><button type="button" className="bo-button secondary" onClick={onClose} disabled={saving}>Cancel</button><button className="bo-button primary" disabled={saving || loadingPlaces}>{saving ? 'Saving…' : 'Save location'}</button></footer>
  </form></div>;
};

export default FulfillmentLocationsManagement;
