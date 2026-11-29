import { type FC, type FormEvent, useEffect, useMemo, useState } from 'react';
import {
  getLocalityOptions,
  listSellerLocations,
  locationErrorMessage,
  saveSellerLocation,
  setLocationStatus,
  type FulfillmentLocation,
  type FulfillmentLocationInput,
  type LocalityOption,
} from '../../services/fulfillmentLocationApi';

const emptyForm: FulfillmentLocationInput = {
  label: '', street_address: '', region_code: '', province_code: '', special_area_code: '',
  locality_code: '', barangay_code: '', postal_code: '', pickup_contact_name: '', pickup_contact_number: '',
};

export const SellerFulfillmentLocationsPage: FC = () => {
  const [locations, setLocations] = useState<FulfillmentLocation[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [editor, setEditor] = useState<FulfillmentLocation | 'new' | null>(null);
  const [busyId, setBusyId] = useState<number | null>(null);
  const [notice, setNotice] = useState('');
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let alive = true;
    listSellerLocations()
      .then((rows) => { if (alive) { setLocations(rows); setError(''); } })
      .catch((cause: unknown) => { if (alive) setError(locationErrorMessage(cause, 'Pickup locations could not be loaded.')); })
      .finally(() => { if (alive) setLoading(false); });
    return () => { alive = false; };
  }, [reload]);

  const changeStatus = async (location: FulfillmentLocation) => {
    setBusyId(location.id); setError(''); setNotice('');
    try {
      const next = location.status === 'active' ? 'inactive' : 'active';
      await setLocationStatus('seller', location.id, next);
      setNotice(`Location ${next === 'active' ? 'activated' : 'deactivated'}.`);
      setReload((value) => value + 1);
    } catch (cause) {
      setError(locationErrorMessage(cause, 'Location status could not be changed.'));
    } finally { setBusyId(null); }
  };

  const saved = () => { setEditor(null); setLoading(true); setReload((value) => value + 1); };

  return <div className="space-y-6">
    <header className="flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between">
      <div><p className="text-xs font-mono uppercase tracking-[0.18em] text-[var(--accent)]">FULFILLMENT</p><h1 className="mt-2 text-2xl font-bold text-[var(--text)]">Pickup locations</h1><p className="mt-2 max-w-2xl text-sm leading-6 text-[var(--text-muted)]">Manage the places your physical books ship from. These locations are separate from your public store profile address.</p></div>
      <button type="button" onClick={() => setEditor('new')} className="rounded-xl bg-[var(--accent)] px-4 py-2.5 text-sm font-semibold text-white hover:brightness-105">＋ Add location</button>
    </header>
    {notice && <p role="status" className="rounded-xl border border-emerald-500/30 bg-emerald-500/10 px-4 py-3 text-sm text-emerald-800 dark:text-emerald-200">{notice}</p>}
    {error && <p role="alert" className="rounded-xl border border-rose-500/30 bg-rose-500/10 px-4 py-3 text-sm text-rose-800 dark:text-rose-200">{error}</p>}
    {loading ? <div className="rounded-2xl border border-[var(--border)] bg-[var(--surface)] p-8 text-sm text-[var(--text-muted)]">Loading your pickup locations…</div> : locations.length === 0 ? <section className="rounded-2xl border border-dashed border-[var(--border)] bg-[var(--surface)] p-8 text-center"><h2 className="font-semibold text-[var(--text)]">No pickup locations yet</h2><p className="mt-2 text-sm text-[var(--text-muted)]">Add a location before creating a physical listing. Your current store profile address will not be copied automatically.</p><button type="button" onClick={() => setEditor('new')} className="mt-5 rounded-xl bg-[var(--accent)] px-4 py-2.5 text-sm font-semibold text-white">Add pickup location</button></section> : <div className="grid gap-4 xl:grid-cols-2">
      {locations.map((location) => <article key={location.id} className="rounded-2xl border border-[var(--border)] bg-[var(--surface)] p-5 shadow-sm">
        <div className="flex flex-wrap items-start justify-between gap-3"><div><div className="flex flex-wrap items-center gap-2"><h2 className="text-lg font-semibold text-[var(--text)]">{location.label}</h2><span className={`rounded-full px-2.5 py-1 text-[10px] font-semibold ${location.status === 'active' ? 'bg-emerald-500/10 text-emerald-700 dark:text-emerald-300' : 'bg-[var(--surface-hover)] text-[var(--text-muted)]'}`}>{location.status}</span></div><p className="mt-1 text-sm text-[var(--text-muted)]">{location.locality_label}</p></div><div className="flex gap-2"><button type="button" onClick={() => setEditor(location)} className="rounded-lg border border-[var(--border)] px-3 py-2 text-xs font-semibold text-[var(--text)] hover:bg-[var(--surface-hover)]">Edit</button><button type="button" disabled={busyId === location.id} onClick={() => void changeStatus(location)} className="rounded-lg border border-[var(--border)] px-3 py-2 text-xs font-semibold text-[var(--text)] disabled:opacity-50">{busyId === location.id ? 'Saving…' : location.status === 'active' ? 'Deactivate' : 'Activate'}</button></div></div>
        {location.locality_is_active === false && <p className="mt-3 rounded-lg bg-amber-500/10 px-3 py-2 text-xs leading-5 text-amber-800 dark:text-amber-200">This saved locality is not in the active reviewed PSGC edition. Edit this location and choose a current locality before assigning it to a listing.</p>}
        <p className="mt-3 text-sm text-[var(--text-muted)]">{location.street_address}{location.postal_code ? ` · ${location.postal_code}` : ''}</p>
        <p className="mt-1 text-xs text-[var(--text-muted)]">Pickup contact: {location.pickup_contact_name} · {location.pickup_contact_number}</p>
        <div className="mt-5 border-t border-[var(--border)] pt-4"><div className="flex flex-wrap items-center justify-between gap-2"><h3 className="text-xs font-semibold uppercase tracking-wider text-[var(--text-muted)]">Listings using this location</h3><span className="text-xs text-[var(--text-muted)]">{location.active_listing_count ?? 0} active · {location.listing_count ?? 0} total</span></div>
          {location.listings?.length ? <ul className="mt-3 space-y-2">{location.listings.map((listing) => <li key={listing.id} className="flex flex-wrap items-center justify-between gap-2 text-sm"><span className="font-medium text-[var(--text)]">{listing.title}</span><span className="text-xs text-[var(--text-muted)]">{listing.format} · {listing.listing_status.replaceAll('_', ' ')}</span></li>)}</ul> : <p className="mt-3 text-sm text-[var(--text-muted)]">No listings are assigned.</p>}
        </div>
      </article>)}
    </div>}
    {editor && <SellerLocationEditor location={editor === 'new' ? null : editor} onClose={() => setEditor(null)} onSaved={saved} />}
  </div>;
};

const SellerLocationEditor: FC<{ location: FulfillmentLocation | null; onClose: () => void; onSaved: () => void }> = ({ location, onClose, onSaved }) => {
  const [form, setForm] = useState<FulfillmentLocationInput>(() => location ? {
    ...emptyForm,
    label: location.label,
    street_address: location.street_address ?? '',
    region_code: location.region_code ?? '',
    province_code: location.province_code ?? '',
    special_area_code: location.special_area_code ?? '',
    locality_code: location.locality_code ?? '',
    barangay_code: location.barangay_code ?? '',
    postal_code: location.postal_code ?? '',
    pickup_contact_name: location.pickup_contact_name ?? '',
    pickup_contact_number: location.pickup_contact_number ?? '',
  } : { ...emptyForm });
  const [regions, setRegions] = useState<LocalityOption[]>([]);
  const [provinces, setProvinces] = useState<LocalityOption[]>([]);
  const [specialAreas, setSpecialAreas] = useState<LocalityOption[]>([]);
  const [regionCities, setRegionCities] = useState<LocalityOption[]>([]);
  const [nestedCities, setNestedCities] = useState<LocalityOption[]>([]);
  const [barangays, setBarangays] = useState<LocalityOption[]>([]);
  const [placeError, setPlaceError] = useState('');
  const [error, setError] = useState('');
  const [loadingPlaces, setLoadingPlaces] = useState(true);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    let alive = true;
    getLocalityOptions('regions').then((rows) => { if (alive) { setRegions(rows); setPlaceError(''); } })
      .catch((cause: unknown) => { if (alive) setPlaceError(locationErrorMessage(cause, 'PSGC regions could not be loaded.')); })
      .finally(() => { if (alive) setLoadingPlaces(false); });
    return () => { alive = false; };
  }, []);

  useEffect(() => {
    let alive = true;
    if (!form.region_code) return;
    Promise.all([
      getLocalityOptions('provinces', form.region_code),
      getLocalityOptions('special-areas', form.region_code),
      getLocalityOptions('cities', form.region_code),
    ]).then(([provinceRows, specialRows, cityRows]) => {
      if (!alive) return;
      setProvinces(provinceRows); setSpecialAreas(specialRows); setRegionCities(cityRows);
    }).catch((cause: unknown) => { if (alive) setPlaceError(locationErrorMessage(cause, 'Localities for this region could not be loaded.')); });
    return () => { alive = false; };
  }, [form.region_code]);

  useEffect(() => {
    let alive = true;
    const parentCode = form.special_area_code || form.province_code;
    if (!parentCode) return;
    getLocalityOptions('cities', parentCode).then((rows) => { if (alive) setNestedCities(rows); })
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

  const cityChoices = useMemo(() => {
    const nested = nestedCities.map((row) => ({ ...row, parent_code: form.special_area_code || form.province_code }));
    const direct = regionCities.map((row) => ({ ...row, parent_code: form.region_code }));
    return [...direct, ...nested].filter((row, index, all) => all.findIndex((item) => item.code === row.code) === index);
  }, [nestedCities, regionCities, form.region_code, form.special_area_code, form.province_code]);

  const set = (field: keyof FulfillmentLocationInput, value: string) => setForm((previous) => ({ ...previous, [field]: value }));
  const submit = async (event: FormEvent) => {
    event.preventDefault(); setSaving(true); setError('');
    try { await saveSellerLocation(form, location?.id); onSaved(); }
    catch (cause) { setError(locationErrorMessage(cause, 'Pickup location could not be saved.')); }
    finally { setSaving(false); }
  };

  const updateCity = (code: string) => {
    const selected = cityChoices.find((item) => item.code === code);
    if (!selected) { setForm((previous) => ({ ...previous, locality_code: '', barangay_code: '' })); return; }
    const underProvince = provinces.some((item) => item.code === selected.parent_code);
    const underSpecial = specialAreas.some((item) => item.code === selected.parent_code);
    setForm((previous) => ({
      ...previous,
      locality_code: code,
      province_code: underProvince ? selected.parent_code : '',
      special_area_code: underSpecial ? selected.parent_code : '',
      barangay_code: '',
    }));
  };

  return <div className="fixed inset-0 z-[220] flex items-center justify-center overflow-y-auto bg-black/55 p-3 sm:p-6" role="presentation" onMouseDown={(event) => { if (event.target === event.currentTarget && !saving) onClose(); }}>
    <form onSubmit={submit} className="my-auto w-full max-w-3xl rounded-2xl border border-[var(--border)] bg-[var(--surface)] p-5 shadow-2xl sm:p-7" role="dialog" aria-modal="true" aria-labelledby="seller-location-title">
      <header className="mb-5 flex items-start justify-between gap-4"><div><p className="text-[10px] font-mono uppercase tracking-[0.16em] text-[var(--accent)]">SELLER PICKUP POINT</p><h2 id="seller-location-title" className="mt-1 text-xl font-bold text-[var(--text)]">{location ? 'Edit location' : 'Add location'}</h2></div><button type="button" onClick={onClose} disabled={saving} aria-label="Close location form" className="rounded-lg border border-[var(--border)] px-3 py-1.5 text-[var(--text)]">×</button></header>
      <div className="grid gap-4 sm:grid-cols-2">
        <label className="text-xs font-semibold text-[var(--text-muted)]">Location label<input required maxLength={120} value={form.label} onChange={(event) => set('label', event.target.value)} className={inputClass} placeholder="Main pickup point" /></label>
        <label className="text-xs font-semibold text-[var(--text-muted)] sm:col-span-2">Street address<input required maxLength={255} value={form.street_address} onChange={(event) => set('street_address', event.target.value)} className={inputClass} autoComplete="street-address" /></label>
        <label className="text-xs font-semibold text-[var(--text-muted)]">Region<select required value={form.region_code} onChange={(event) => { setProvinces([]); setSpecialAreas([]); setRegionCities([]); setNestedCities([]); setBarangays([]); setPlaceError(''); setForm((previous) => ({ ...previous, region_code: event.target.value, province_code: '', special_area_code: '', locality_code: '', barangay_code: '' })); }} className={inputClass}><option value="">Choose region</option>{regions.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
        <label className="text-xs font-semibold text-[var(--text-muted)]">Province <span className="font-normal">(if applicable)</span><select value={form.province_code} disabled={!form.region_code || !provinces.length} onChange={(event) => { setNestedCities([]); setBarangays([]); setPlaceError(''); setForm((previous) => ({ ...previous, province_code: event.target.value, special_area_code: '', locality_code: '', barangay_code: '' })); }} className={inputClass}><option value="">{provinces.length ? 'Direct region city or special area' : 'No province for this region'}</option>{provinces.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
        <label className="text-xs font-semibold text-[var(--text-muted)] sm:col-span-2">PSA special area <span className="font-normal">(if applicable)</span><select value={form.special_area_code} disabled={!form.region_code || !specialAreas.length} onChange={(event) => { setNestedCities([]); setBarangays([]); setPlaceError(''); setForm((previous) => ({ ...previous, special_area_code: event.target.value, province_code: '', locality_code: '', barangay_code: '' })); }} className={inputClass}><option value="">No special area selected</option>{specialAreas.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
        <label className="text-xs font-semibold text-[var(--text-muted)]">City / municipality<select required value={form.locality_code} disabled={!form.region_code || loadingPlaces} onChange={(event) => { setBarangays([]); setPlaceError(''); updateCity(event.target.value); }} className={inputClass}><option value="">Choose city or municipality</option>{regionCities.length > 0 && <optgroup label="Directly under region">{regionCities.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</optgroup>}{nestedCities.length > 0 && <optgroup label={form.special_area_code ? 'PSA special area' : 'Selected province'}>{nestedCities.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</optgroup>}</select></label>
        <label className="text-xs font-semibold text-[var(--text-muted)]">Barangay <span className="font-normal">(optional)</span><select value={form.barangay_code} disabled={!form.locality_code || !barangays.length} onChange={(event) => set('barangay_code', event.target.value)} className={inputClass}><option value="">No barangay selected</option>{barangays.map((row) => <option key={row.code} value={row.code}>{row.name}</option>)}</select></label>
        <label className="text-xs font-semibold text-[var(--text-muted)]">Postal code <span className="font-normal">(optional)</span><input inputMode="numeric" maxLength={4} pattern="[0-9]{4}" value={form.postal_code} onChange={(event) => set('postal_code', event.target.value)} className={inputClass} /></label>
        <label className="text-xs font-semibold text-[var(--text-muted)]">Pickup contact name<input required maxLength={160} value={form.pickup_contact_name} onChange={(event) => set('pickup_contact_name', event.target.value)} className={inputClass} autoComplete="name" /></label>
        <label className="text-xs font-semibold text-[var(--text-muted)]">Pickup contact number<input required maxLength={20} inputMode="tel" value={form.pickup_contact_number} onChange={(event) => set('pickup_contact_number', event.target.value)} className={inputClass} placeholder="09171234567" autoComplete="tel" /></label>
      </div>
      {placeError && <p role="alert" className="mt-4 rounded-lg bg-amber-500/10 px-3 py-2 text-xs text-amber-800 dark:text-amber-200">{placeError}</p>}
      {location && !form.locality_code && location.locality_name && <p className="mt-4 text-xs text-amber-700 dark:text-amber-300">Saved locality “{location.locality_name}” is no longer in the active PSGC choices. Choose a current locality before saving.</p>}
      {error && <p role="alert" className="mt-4 rounded-lg bg-rose-500/10 px-3 py-2 text-sm text-rose-800 dark:text-rose-200">{error}</p>}
      <footer className="mt-6 flex justify-end gap-2"><button type="button" onClick={onClose} disabled={saving} className="rounded-xl border border-[var(--border)] px-4 py-2.5 text-sm font-semibold">Cancel</button><button disabled={saving || loadingPlaces} className="rounded-xl bg-[var(--accent)] px-4 py-2.5 text-sm font-semibold text-white disabled:opacity-50">{saving ? 'Saving…' : 'Save location'}</button></footer>
    </form>
  </div>;
};

const inputClass = 'mt-1.5 block w-full rounded-xl border border-[var(--border)] bg-[var(--bg)] px-3 py-2.5 text-sm font-normal text-[var(--text)] outline-none focus:border-[var(--accent)]';

export default SellerFulfillmentLocationsPage;
