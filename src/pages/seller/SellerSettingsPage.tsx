import { type FC, useState, useEffect, useRef, useCallback } from 'react';
import { Link } from 'react-router-dom';
import { BannerCropEditor } from '../../components/BannerCropEditor';
import AccountAvatar from '../../components/AccountAvatar';
import { useAuth } from '../../contexts/AuthContext';
import { removeAccountAvatar, uploadAccountAvatar } from '../../services/avatarApi';
import {
  getSellerProfile,
  saveSellerProfile,
  uploadSellerLogo,
  uploadSellerBanner,
  removeSellerLogo,
  removeSellerBanner,
  type SellerProfile,
  type SaveProfilePayload,
  type ApiErrorResponse,
} from '../../services/sellerProfileApi';
import {
  getSellerPrimaryLocation,
  listSellerLocations,
  locationErrorMessage,
  setSellerPrimaryLocation,
  type FulfillmentLocation,
  LocationApiError,
} from '../../services/fulfillmentLocationApi';

// ── Types ────────────────────────────────────────────────────────────────────

interface FormData {
  store_name: string;
  bio: string;
}

type FormErrors = Partial<Record<keyof FormData, string>>;

const emptyForm: FormData = {
  store_name: '',
  bio: '',
};

function profileToForm(profile: SellerProfile | null): FormData {
  if (!profile) return { ...emptyForm };
  return {
    store_name: profile.store_name ?? '',
    bio: profile.bio ?? '',
  };
}

// ── Component ────────────────────────────────────────────────────────────────

export const SellerSettingsPage: FC = () => {
  const { user, refreshAuth } = useAuth();
  // Loading & state
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [successMsg, setSuccessMsg] = useState<string | null>(null);
  const [generalError, setGeneralError] = useState<string | null>(null);

  // Profile data
  const [hasProfile, setHasProfile] = useState(false);
  const [profile, setProfile] = useState<SellerProfile | null>(null);
  const [form, setForm] = useState<FormData>({ ...emptyForm });
  const [errors, setErrors] = useState<FormErrors>({});
  const [primaryLocationId, setPrimaryLocationId] = useState<number | null>(null);
  const [primaryHasProfile, setPrimaryHasProfile] = useState(false);
  const [activeFulfillmentLocations, setActiveFulfillmentLocations] = useState<FulfillmentLocation[]>([]);
  const [primaryLoading, setPrimaryLoading] = useState(true);
  const [primarySaving, setPrimarySaving] = useState(false);
  const [primaryError, setPrimaryError] = useState<string | null>(null);
  const [primaryNotice, setPrimaryNotice] = useState<string | null>(null);

  // Image uploads
  const [logoPath, setLogoPath] = useState<string | null>(null);
  const [bannerPath, setBannerPath] = useState<string | null>(null);
  const [avatarDraft, setAvatarDraft] = useState<File | null>(null);
  const [avatarDraftUrl, setAvatarDraftUrl] = useState<string | null>(null);
  const [avatarRemovalPending, setAvatarRemovalPending] = useState(false);
  const [bannerDraft, setBannerDraft] = useState<File | null>(null);
  const [bannerCropFile, setBannerCropFile] = useState<File | null>(null);
  const [bannerDraftUrl, setBannerDraftUrl] = useState<string | null>(null);
  const [bannerRemovalPending, setBannerRemovalPending] = useState(false);
  const [uploadingLogo, setUploadingLogo] = useState(false);
  const [logoError, setLogoError] = useState<string | null>(null);
  const [bannerError, setBannerError] = useState<string | null>(null);
  const logoInputRef = useRef<HTMLInputElement>(null);
  const bannerInputRef = useRef<HTMLInputElement>(null);
  const avatarInputRef = useRef<HTMLInputElement>(null);
  const avatarDraftUrlRef = useRef<string | null>(null);
  const bannerDraftUrlRef = useRef<string | null>(null);
  const saveInProgressRef = useRef(false);
  const profileRequestIdRef = useRef(0);
  const primaryRequestIdRef = useRef(0);

  // ── Load profile ─────────────────────────────────────────────────────────

  const applyProfile = useCallback((data: Awaited<ReturnType<typeof getSellerProfile>>) => {
    setHasProfile(data.has_profile);
    setProfile(data.profile);
    setForm(profileToForm(data.profile));
    setLogoPath(data.profile?.logo_path ?? null);
    setBannerPath(data.profile?.banner_path ?? null);
  }, []);

  const loadProfile = useCallback(async () => {
    const requestId = ++profileRequestIdRef.current;
    try {
      const data = await getSellerProfile();
      if (requestId !== profileRequestIdRef.current) return;
      applyProfile(data);
    } catch (err: unknown) {
      if (requestId !== profileRequestIdRef.current) return;
      const apiErr = err as ApiErrorResponse;
      setLoadError(apiErr?.message ?? 'Failed to load store profile.');
    } finally {
      if (requestId === profileRequestIdRef.current) setLoading(false);
    }
  }, [applyProfile]);

  useEffect(() => {
    let active = true;
    const requestId = ++profileRequestIdRef.current;
    void getSellerProfile()
      .then((data) => {
        if (active && requestId === profileRequestIdRef.current) applyProfile(data);
      })
      .catch((err: unknown) => {
        if (!active || requestId !== profileRequestIdRef.current) return;
        const apiErr = err as ApiErrorResponse;
        setLoadError(apiErr?.message ?? 'Failed to load store profile.');
      })
      .finally(() => {
        if (active && requestId === profileRequestIdRef.current) setLoading(false);
      });
    return () => {
      active = false;
      if (requestId === profileRequestIdRef.current) profileRequestIdRef.current += 1;
    };
  }, [applyProfile]);

  useEffect(() => {
    let active = true;
    const requestId = ++primaryRequestIdRef.current;
    void Promise.all([listSellerLocations(true), getSellerPrimaryLocation()])
      .then(([locations, primary]) => {
        if (!active || requestId !== primaryRequestIdRef.current) return;
        setActiveFulfillmentLocations(locations);
        setPrimaryLocationId(primary.primary_location_id);
        setPrimaryHasProfile(primary.has_profile);
      })
      .catch((error: unknown) => {
        if (!active || requestId !== primaryRequestIdRef.current) return;
        setPrimaryError(error instanceof LocationApiError
          ? error.message
          : locationErrorMessage(error, 'Primary pickup location could not be loaded.'));
      })
      .finally(() => {
        if (active && requestId === primaryRequestIdRef.current) setPrimaryLoading(false);
      });
    return () => {
      active = false;
      if (requestId === primaryRequestIdRef.current) primaryRequestIdRef.current += 1;
    };
  }, []);

  const retryProfileLoad = () => {
    setLoading(true);
    setLoadError(null);
    void loadProfile();
  };

  const replacePreviewUrl = (ref: React.MutableRefObject<string | null>, setUrl: (url: string | null) => void, file: File | null) => {
    if (ref.current) URL.revokeObjectURL(ref.current);
    const nextUrl = file ? URL.createObjectURL(file) : null;
    ref.current = nextUrl;
    setUrl(nextUrl);
  };

  useEffect(() => () => {
    if (avatarDraftUrlRef.current) URL.revokeObjectURL(avatarDraftUrlRef.current);
    if (bannerDraftUrlRef.current) URL.revokeObjectURL(bannerDraftUrlRef.current);
  }, []);

  // ── Form helpers ─────────────────────────────────────────────────────────

  const updateField = (field: keyof FormData, value: string) => {
    setForm((prev) => ({ ...prev, [field]: value }));
    // Clear field error on change
    if (errors[field]) {
      setErrors((prev) => {
        const next = { ...prev };
        delete next[field];
        return next;
      });
    }
    // Clear success/general messages on edit
    setSuccessMsg(null);
    setGeneralError(null);
  };

  const validateForm = (): FormErrors => {
    const e: FormErrors = {};
    const name = form.store_name.trim();
    if (!name) {
      e.store_name = 'Store name is required.';
    } else if (name.length < 2) {
      e.store_name = 'Store name must be at least 2 characters.';
    } else if (name.length > 150) {
      e.store_name = 'Store name cannot exceed 150 characters.';
    }
    if (form.bio.length > 5000) {
      e.bio = 'Biography cannot exceed 5,000 characters.';
    }
    return e;
  };

  // ── Save profile ─────────────────────────────────────────────────────────

  const handleSave = async () => {
    if (saveInProgressRef.current) return;
    saveInProgressRef.current = true;
    setSuccessMsg(null);
    setGeneralError(null);

    const validationErrors = validateForm();
    if (Object.keys(validationErrors).length > 0) {
      setErrors(validationErrors);
      saveInProgressRef.current = false;
      return;
    }
    setErrors({});

    const payload: SaveProfilePayload = {
      store_name: form.store_name.trim(),
      bio: form.bio.trim() || null,
    };

    setSaving(true);
    const failures: string[] = [];
    try {
      const data = await saveSellerProfile(payload);
      setProfile(data.profile);
      setHasProfile(true);
      setForm(profileToForm(data.profile));
      setPrimaryHasProfile(true);
    } catch (err: unknown) {
      const apiErr = err as ApiErrorResponse;
      if (apiErr?.errors) {
        setErrors(apiErr.errors as FormErrors);
      }
      failures.push(`Store profile: ${apiErr?.message ?? 'save failed.'}`);
    }

    if (avatarDraft) {
      try {
        const result = await uploadAccountAvatar(avatarDraft);
        const refreshedUser = await refreshAuth();
        if (!refreshedUser || refreshedUser.avatar_url !== result.avatar_url) {
          throw new Error('The uploaded picture was not reflected by the authenticated account refresh.');
        }
        setAvatarDraft(null);
        setAvatarRemovalPending(false);
        replacePreviewUrl(avatarDraftUrlRef, setAvatarDraftUrl, null);
      } catch (err: unknown) {
        failures.push(`Profile picture: ${err instanceof Error ? err.message : 'save failed.'}`);
      }
    } else if (avatarRemovalPending) {
      try {
        await removeAccountAvatar();
        const refreshedUser = await refreshAuth();
        if (!refreshedUser || refreshedUser.avatar_url) throw new Error('Avatar removal was not reflected by the account refresh.');
        setAvatarRemovalPending(false);
      } catch (err: unknown) {
        failures.push(`Profile picture: ${err instanceof Error ? err.message : 'removal failed.'}`);
      }
    }

    if (bannerDraft) {
      try {
        const result = await uploadSellerBanner(bannerDraft);
        setBannerPath(result.banner_path ?? null);
        setBannerDraft(null);
        setBannerRemovalPending(false);
        replacePreviewUrl(bannerDraftUrlRef, setBannerDraftUrl, null);
      } catch (err: unknown) {
        const apiErr = err as ApiErrorResponse;
        failures.push(`Store banner: ${apiErr?.message ?? 'save failed.'}`);
      }
    } else if (bannerRemovalPending) {
      try {
        await removeSellerBanner();
        setBannerPath(null);
        setBannerRemovalPending(false);
      } catch (err: unknown) {
        const apiErr = err as ApiErrorResponse;
        failures.push(`Store banner: ${apiErr?.message ?? 'removal failed.'}`);
      }
    }

    if (failures.length) {
      setGeneralError(`Some changes were not saved. ${failures.join(' ')}`);
    } else {
      setSuccessMsg('Store profile and staged identity changes saved successfully.');
    }
    setSaving(false);
    saveInProgressRef.current = false;
  };

  const handleAvatarSelect = (event: React.ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    event.target.value = '';
    if (!file) return;
    setGeneralError(null);
    if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type)) {
      setGeneralError('Profile picture: choose a JPEG, PNG, or WebP image.');
      return;
    }
    if (file.size < 1 || file.size > 5 * 1024 * 1024) {
      setGeneralError('Profile picture: image must be no larger than 5 MB.');
      return;
    }
    setAvatarDraft(file);
    setAvatarRemovalPending(false);
    replacePreviewUrl(avatarDraftUrlRef, setAvatarDraftUrl, file);
  };

  const handleAvatarRemovalStage = () => {
    setAvatarDraft(null);
    replacePreviewUrl(avatarDraftUrlRef, setAvatarDraftUrl, null);
    setAvatarRemovalPending(Boolean(user?.avatar_url));
  };

  // ── Image uploads ────────────────────────────────────────────────────────

  const handleLogoSelect = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    // Reset input so the same file can be re-selected
    if (logoInputRef.current) logoInputRef.current.value = '';

    setLogoError(null);
    setUploadingLogo(true);
    try {
      const data = await uploadSellerLogo(file);
      setLogoPath(data.logo_path ?? null);
      setSuccessMsg(data.message ?? 'Logo uploaded.');
    } catch (err: unknown) {
      const apiErr = err as ApiErrorResponse;
      setLogoError(apiErr?.message ?? 'Failed to upload logo.');
    } finally {
      setUploadingLogo(false);
    }
  };

  const handleBannerSelect = (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    if (bannerInputRef.current) bannerInputRef.current.value = '';

    setBannerError(null);
    if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type)) {
      setBannerError('Only JPEG, PNG, and WebP image formats are permitted.');
      return;
    }
    if (file.size <= 0 || file.size > 5 * 1024 * 1024) {
      setBannerError('Uploaded image cannot exceed 5 MB.');
      return;
    }
    setBannerCropFile(file);
  };

  const handleBannerConfirm = async (file: File) => {
    setBannerDraft(file);
    setBannerCropFile(null);
    setBannerRemovalPending(false);
    replacePreviewUrl(bannerDraftUrlRef, setBannerDraftUrl, file);
    setBannerError(null);
  };

  const handleRemoveLogo = async () => {
    setLogoError(null);
    setUploadingLogo(true);
    try {
      await removeSellerLogo();
      setLogoPath(null);
    } catch (err: unknown) {
      const apiErr = err as ApiErrorResponse;
      setLogoError(apiErr?.message ?? 'Failed to remove logo.');
    } finally {
      setUploadingLogo(false);
    }
  };

  const handleRemoveBanner = () => {
    setBannerDraft(null);
    replacePreviewUrl(bannerDraftUrlRef, setBannerDraftUrl, null);
    setBannerRemovalPending(Boolean(bannerPath));
    setBannerError(null);
  };

  const handlePrimaryLocationChange = async (value: string) => {
    const locationId = value ? Number(value) : null;
    setPrimarySaving(true);
    setPrimaryError(null);
    setPrimaryNotice(null);
    try {
      const result = await setSellerPrimaryLocation(locationId);
      setPrimaryLocationId(result.primary_location_id);
      setPrimaryNotice(result.message);
    } catch (error: unknown) {
      setPrimaryError(locationErrorMessage(error, 'Primary pickup location could not be updated.'));
    } finally {
      setPrimarySaving(false);
    }
  };

  // ── Render ───────────────────────────────────────────────────────────────

  // Loading skeleton
  if (loading) {
    return (
      <div className="flex flex-col items-center justify-center min-h-[60vh] gap-3">
        <div className="w-8 h-8 border-2 border-[var(--border)] border-t-[var(--accent)] rounded-full animate-spin" />
        <span className="text-sm text-[var(--text-muted)] font-mono">Loading store profile…</span>
      </div>
    );
  }

  // Load error
  if (loadError) {
    return (
      <div className="space-y-6">
        <div className="rounded-xl border border-red-500/30 bg-red-500/5 p-6 text-center">
          <h2 className="text-lg font-bold text-[var(--text)]">Unable to Load Store Profile</h2>
          <p className="mt-2 text-sm text-[var(--text-muted)]">{loadError}</p>
          <button
            onClick={retryProfileLoad}
            className="mt-4 px-4 py-2 rounded-lg border border-[var(--border)] bg-[var(--surface)] text-sm font-mono font-medium hover:bg-[var(--surface-hover)] transition-colors"
          >
            Retry
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="space-y-6 animate-fadeIn">
      {/* Page Header */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4 pb-4 border-b border-[var(--border)]">
        <div>
          <div className="inline-flex items-center gap-2 px-2.5 py-0.5 rounded-full text-xs font-mono border border-purple-500/30 bg-purple-500/10 text-purple-600 dark:text-purple-400 mb-2">
            <span className="w-1.5 h-1.5 rounded-full bg-purple-500" />
            <span>{hasProfile ? 'Profile Active' : 'New Profile'}</span>
          </div>
          <h1 className="text-2xl font-bold tracking-tight text-[var(--text)]">
            Store Profile & Settings
          </h1>
          <p className="mt-1 text-sm text-[var(--text-muted)]">
            {hasProfile
              ? 'Manage your storefront identity and merchant branding.'
              : 'Set up your storefront identity before listing books on the marketplace.'}
          </p>
        </div>
        <Link
          to="/seller/overview"
          className="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-lg border border-[var(--border)] bg-[var(--surface)] text-xs font-mono font-medium hover:bg-[var(--surface-hover)] transition-colors self-start sm:self-auto"
        >
          ← Back to Overview
        </Link>
      </div>

      {/* Success / Error Banners */}
      {successMsg && (
        <div className="flex items-center gap-3 p-3.5 rounded-xl border border-emerald-500/30 bg-emerald-500/5 text-sm">
          <span className="w-5 h-5 flex items-center justify-center rounded-full bg-emerald-500/20 text-emerald-600 shrink-0">✓</span>
          <span className="text-emerald-700 dark:text-emerald-400">{successMsg}</span>
          <button onClick={() => setSuccessMsg(null)} className="ml-auto text-emerald-500 hover:text-emerald-700 font-bold text-xs">✕</button>
        </div>
      )}
      {generalError && (
        <div className="flex items-center gap-3 p-3.5 rounded-xl border border-red-500/30 bg-red-500/5 text-sm">
          <span className="w-5 h-5 flex items-center justify-center rounded-full bg-red-500/20 text-red-600 shrink-0">!</span>
          <span className="text-red-700 dark:text-red-400">{generalError}</span>
          <button onClick={() => setGeneralError(null)} className="ml-auto text-red-500 hover:text-red-700 font-bold text-xs">✕</button>
        </div>
      )}

      <section className="rounded-xl border border-[var(--border)] bg-[var(--surface)] overflow-hidden">
        <div className="px-5 py-4 border-b border-[var(--border)] bg-[var(--surface-hover)]/50">
          <h2 className="text-base font-semibold text-[var(--text)]">Account Identity</h2>
          <p className="text-xs text-[var(--text-muted)] mt-0.5">Your personal picture is shared across Bookify. Store logos are separate.</p>
        </div>
        <div className="flex flex-wrap items-center gap-4 p-5 md:p-6">
          <AccountAvatar user={user} size="large" avatarUrlOverride={avatarRemovalPending ? null : avatarDraftUrl ?? undefined} />
          <div className="min-w-0 flex-1">
            <p className="font-semibold text-[var(--text)]">{user?.first_name} {user?.last_name}</p>
            <p className="mt-1 text-xs text-[var(--text-muted)]">Without a customized picture, Bookify shows your initials.</p>
            <div className="mt-3 flex flex-wrap gap-2">
              <button type="button" onClick={() => avatarInputRef.current?.click()} disabled={saving} className="rounded-lg bg-[var(--accent)] px-3 py-2 text-xs font-semibold text-white hover:bg-[var(--accent-hover)] disabled:opacity-60">{avatarDraft ? 'Change staged picture' : user?.avatar_url && !avatarRemovalPending ? 'Change picture' : 'Choose picture'}</button>
              {(avatarDraft || user?.avatar_url) && <button type="button" onClick={handleAvatarRemovalStage} disabled={saving} className="rounded-lg border border-[var(--border)] px-3 py-2 text-xs font-semibold text-[var(--text)] hover:bg-[var(--surface-hover)] disabled:opacity-60">{avatarRemovalPending ? 'Removal staged' : 'Use initials instead'}</button>}
              {avatarRemovalPending && <button type="button" onClick={() => setAvatarRemovalPending(false)} disabled={saving} className="rounded-lg border border-[var(--border)] px-3 py-2 text-xs font-semibold text-[var(--text)] disabled:opacity-60">Undo</button>}
            </div>
            <input ref={avatarInputRef} type="file" accept="image/jpeg,image/png,image/webp" className="hidden" onChange={handleAvatarSelect} aria-label="Choose account profile picture" />
            {(avatarDraft || avatarRemovalPending) && <p className="mt-2 text-xs text-[var(--accent)]" role="status">Picture change staged. Click Save Changes to apply it.</p>}
          </div>
        </div>
      </section>

      {/* ═══ SECTION: Store Identity ══════════════════════════════════════ */}
      <section className="rounded-xl border border-[var(--border)] bg-[var(--surface)] overflow-hidden">
        <div className="px-5 py-4 border-b border-[var(--border)] bg-[var(--surface-hover)]/50">
          <h2 className="text-base font-semibold text-[var(--text)]">Store Identity</h2>
          <p className="text-xs text-[var(--text-muted)] font-mono mt-0.5">Your public bookstore name and description</p>
        </div>
        <div className="p-5 md:p-6 space-y-5">
          {/* Store Name */}
          <FieldGroup label="Store Name" required error={errors.store_name} hint="Visible on your public storefront and in marketplace listings.">
            <input
              type="text"
              value={form.store_name}
              onChange={(e) => updateField('store_name', e.target.value)}
              placeholder="e.g. Juan's Rare Book Shop"
              maxLength={150}
              className={inputClasses(errors.store_name)}
            />
            <CharCount current={form.store_name.length} max={150} />
          </FieldGroup>

          {/* Bio */}
          <FieldGroup label="Store Biography" error={errors.bio} hint="Describe your bookstore, specialties, and what buyers can expect.">
            <textarea
              value={form.bio}
              onChange={(e) => updateField('bio', e.target.value)}
              placeholder="Tell buyers about your bookstore…"
              rows={4}
              maxLength={5000}
              className={inputClasses(errors.bio) + ' resize-y min-h-[100px]'}
            />
            <CharCount current={form.bio.length} max={5000} />
          </FieldGroup>
        </div>
      </section>

      {/* ═══ SECTION: Store Branding (Logo & Banner) ════════════════════ */}
      <section className="rounded-xl border border-[var(--border)] bg-[var(--surface)] overflow-hidden">
        <div className="px-5 py-4 border-b border-[var(--border)] bg-[var(--surface-hover)]/50">
          <h2 className="text-base font-semibold text-[var(--text)]">Store Branding</h2>
          <p className="text-xs text-[var(--text-muted)] font-mono mt-0.5">Logo and banner images for your storefront</p>
        </div>
        <div className="p-5 md:p-6 space-y-6">
          {/* Logo Upload */}
          <div>
            <label className="block text-xs font-mono font-semibold uppercase tracking-wider text-[var(--text-muted)] mb-2">
              Store Logo
              <span className="ml-1 text-[10px] font-normal normal-case tracking-normal text-[var(--text-muted)]">
                — JPEG, PNG, or WebP · Max 2 MB · Min 50×50 px
              </span>
            </label>
            <div className="flex items-center gap-4">
              {/* Preview */}
              <div className="w-20 h-20 rounded-xl border-2 border-dashed border-[var(--border)] bg-[var(--surface-hover)] flex items-center justify-center overflow-hidden shrink-0">
                {logoPath ? (
                  <img src={logoPath} alt="Store logo" className="w-full h-full object-cover rounded-lg" />
                ) : (
                  <span className="text-2xl text-[var(--text-muted)]">📷</span>
                )}
              </div>
              <div className="flex flex-col gap-2">
                <div className="flex items-center gap-2">
                  <button
                    type="button"
                    onClick={() => logoInputRef.current?.click()}
                    disabled={uploadingLogo}
                    className="px-3 py-1.5 rounded-lg border border-[var(--border)] bg-[var(--surface)] text-xs font-mono font-medium hover:bg-[var(--surface-hover)] transition-colors disabled:opacity-50"
                  >
                    {uploadingLogo ? 'Uploading…' : logoPath ? 'Replace Logo' : 'Upload Logo'}
                  </button>
                  {logoPath && (
                    <button
                      type="button"
                      onClick={handleRemoveLogo}
                      disabled={uploadingLogo}
                      className="px-3 py-1.5 rounded-lg border border-red-500/30 text-xs font-mono font-medium text-red-600 dark:text-red-400 hover:bg-red-500/10 transition-colors disabled:opacity-50"
                    >
                      Remove
                    </button>
                  )}
                </div>
                {logoError && <p className="text-xs text-red-600 dark:text-red-400">{logoError}</p>}
              </div>
              <input
                ref={logoInputRef}
                type="file"
                accept="image/jpeg,image/png,image/webp"
                onChange={handleLogoSelect}
                className="hidden"
              />
            </div>
          </div>

          {/* Banner Upload */}
          <div>
            <label className="block text-xs font-mono font-semibold uppercase tracking-wider text-[var(--text-muted)] mb-2">
              Store Banner
              <span className="ml-1 text-[10px] font-normal normal-case tracking-normal text-[var(--text-muted)]">
                — JPEG, PNG, or WebP · Max 5 MB · Min 200×60 px
              </span>
            </label>
            <div className="space-y-3">
              {/* Banner Preview */}
              <div className="w-full aspect-[3/1] rounded-xl border border-[var(--border)] flex items-center justify-center overflow-hidden" style={{ background: 'radial-gradient(ellipse at 18% 20%, color-mix(in srgb, var(--accent) 20%, transparent), transparent 58%), linear-gradient(120deg, var(--surface-hover), var(--surface), color-mix(in srgb, var(--accent) 10%, var(--surface)))' }}>
                {bannerDraftUrl || (bannerPath && !bannerRemovalPending) ? (
                  <img src={bannerDraftUrl ?? bannerPath ?? undefined} alt={bannerDraftUrl ? 'Staged store banner preview' : 'Store banner'} className="w-full h-full object-cover rounded-lg" />
                ) : (
                  <div className="text-center">
                    <span className="text-3xl text-[var(--text-muted)]">🖼️</span>
                    <p className="text-xs text-[var(--text-muted)] mt-1">No banner uploaded</p>
                  </div>
                )}
              </div>
              <div className="flex items-center gap-2">
                <button
                  type="button"
                  onClick={() => bannerInputRef.current?.click()}
                  disabled={saving}
                  className="px-3 py-1.5 rounded-lg border border-[var(--border)] bg-[var(--surface)] text-xs font-mono font-medium hover:bg-[var(--surface-hover)] transition-colors disabled:opacity-50"
                >
                  {bannerDraft ? 'Replace Staged Banner' : bannerPath ? 'Replace Banner' : 'Choose Banner'}
                </button>
                {(bannerPath || bannerDraft) && (
                  <button
                    type="button"
                    onClick={handleRemoveBanner}
                    disabled={saving}
                    className="px-3 py-1.5 rounded-lg border border-red-500/30 text-xs font-mono font-medium text-red-600 dark:text-red-400 hover:bg-red-500/10 transition-colors disabled:opacity-50"
                  >
                    {bannerRemovalPending ? 'Removal Staged' : 'Use Default Banner'}
                  </button>
                )}
              </div>
              {bannerRemovalPending && <button type="button" onClick={() => setBannerRemovalPending(false)} disabled={saving} className="px-3 py-1.5 rounded-lg border border-[var(--border)] text-xs font-mono font-medium text-[var(--text)]">Undo banner removal</button>}
              {(bannerDraft || bannerRemovalPending) && <p className="text-xs text-[var(--accent)]" role="status">Banner change staged. Click Save Changes to apply it.</p>}
              {bannerError && <p className="text-xs text-red-600 dark:text-red-400">{bannerError}</p>}
              <input
                ref={bannerInputRef}
                type="file"
                accept="image/jpeg,image/png,image/webp"
                onChange={handleBannerSelect}
                className="hidden"
              />
            </div>
          </div>
        </div>
      </section>

      {/* Primary storefront pickup preference; location details remain managed on the dedicated page. */}
      <section className="rounded-xl border border-[var(--border)] bg-[var(--surface)] overflow-hidden">
        <div className="px-5 py-4 border-b border-[var(--border)] bg-[var(--surface-hover)]/50">
          <h2 className="text-base font-semibold text-[var(--text)]">Primary Pickup Location</h2>
          <p className="text-xs text-[var(--text-muted)] mt-0.5">Choose the active locality shown as your store’s primary pickup area. This does not change any listing’s assigned pickup location.</p>
        </div>
        <div className="p-5 md:p-6 space-y-4">
          {primaryError && <p className="rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-xs leading-5 text-amber-800 dark:text-amber-200" role="alert">{primaryError}</p>}
          {primaryNotice && <p className="text-xs text-emerald-700 dark:text-emerald-300" role="status">{primaryNotice}</p>}
          {primaryLoading ? <p className="text-sm text-[var(--text-muted)]" role="status">Loading pickup locations…</p> : primaryLocationId !== null && !activeFulfillmentLocations.some((location) => location.id === primaryLocationId) ? (
            <p className="rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-xs leading-5 text-amber-800 dark:text-amber-200">Your saved primary location is inactive or no longer valid in the active PSGC edition. Choose a current location below or clear the selection.</p>
          ) : primaryLocationId === null ? (
            <p className="text-sm text-[var(--text-muted)]">No primary pickup location has been selected.</p>
          ) : null}
          {primaryLocationId !== null && activeFulfillmentLocations.find((location) => location.id === primaryLocationId) && (
            <div className="rounded-lg border border-[var(--border)] bg-[var(--bg)] p-4">
              <p className="text-sm font-semibold text-[var(--text)]">{activeFulfillmentLocations.find((location) => location.id === primaryLocationId)?.label}</p>
              <p className="mt-1 text-xs text-[var(--text-muted)]">{activeFulfillmentLocations.find((location) => location.id === primaryLocationId)?.locality_label}</p>
            </div>
          )}
          <label className="block text-xs font-semibold text-[var(--text-muted)]">
            Primary location
            <select
              value={primaryLocationId !== null && activeFulfillmentLocations.some((location) => location.id === primaryLocationId) ? String(primaryLocationId) : ''}
              disabled={primaryLoading || primarySaving || !hasProfile || !primaryHasProfile}
              onChange={(event) => void handlePrimaryLocationChange(event.target.value)}
              className="mt-1.5 w-full rounded-lg border border-[var(--border)] bg-[var(--bg)] px-3 py-2.5 text-sm text-[var(--text)] outline-none focus:border-[var(--accent)] disabled:opacity-60"
            >
              <option value="">No primary pickup location</option>
              {activeFulfillmentLocations.map((location) => (
                <option key={location.id} value={location.id}>{location.label} · {location.locality_label}</option>
              ))}
            </select>
            {!hasProfile && <span className="mt-1 block font-normal">Save your store profile before selecting a primary location.</span>}
            {hasProfile && activeFulfillmentLocations.length === 0 && !primaryLoading && <span className="mt-1 block font-normal">Add and activate a valid pickup location first.</span>}
          </label>
          <Link to="/seller/fulfillment-locations" className="inline-flex items-center rounded-lg border border-[var(--border)] px-3 py-2 text-xs font-semibold text-[var(--text)] hover:border-[var(--accent)] hover:text-[var(--accent)]">
            Manage pickup locations
          </Link>
        </div>
      </section>
      {/* ═══ Save Button ═════════════════════════════════════════════════ */}
      <div className="flex items-center justify-between gap-4 pt-2 pb-4">
        <p className="text-xs text-[var(--text-muted)] font-mono">
          {hasProfile
            ? `Profile last updated: ${profile?.updated_at ? new Date(profile.updated_at).toLocaleString() : '—'}`
            : 'No store profile created yet.'}
        </p>
        <button
          type="button"
          onClick={handleSave}
          disabled={saving}
          className="px-6 py-2.5 rounded-xl bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-white font-mono font-semibold text-sm shadow-sm transition-all disabled:opacity-50 disabled:cursor-not-allowed"
        >
          {saving ? 'Saving…' : hasProfile ? 'Save Changes' : 'Create Store Profile'}
        </button>
      </div>
      {bannerCropFile && (
        <BannerCropEditor
          file={bannerCropFile}
          saving={saving}
          uploadError={bannerError}
          onCancel={() => { setBannerCropFile(null); setBannerError(null); }}
          onConfirm={handleBannerConfirm}
        />
      )}
    </div>
  );
};

// ── Reusable sub-components ──────────────────────────────────────────────────

interface FieldGroupProps {
  label: string;
  required?: boolean;
  error?: string;
  hint?: string;
  children: React.ReactNode;
}

const FieldGroup: FC<FieldGroupProps> = ({ label, required, error, hint, children }) => (
  <div>
    <label className="block text-xs font-mono font-semibold uppercase tracking-wider text-[var(--text-muted)] mb-1.5">
      {label}
      {required && <span className="text-red-500 ml-0.5">*</span>}
    </label>
    {children}
    {hint && !error && (
      <p className="mt-1 text-[11px] text-[var(--text-muted)]">{hint}</p>
    )}
    {error && (
      <p className="mt-1 text-[11px] text-red-600 dark:text-red-400">{error}</p>
    )}
  </div>
);

function inputClasses(error?: string): string {
  const base =
    'w-full px-3 py-2 rounded-lg border bg-[var(--bg)] text-sm font-mono text-[var(--text)] placeholder:text-[var(--text-muted)]/50 transition-colors focus:outline-none focus:ring-2 focus:ring-[var(--accent)]/30 focus:border-[var(--accent)]';
  return error
    ? `${base} border-red-500/60 focus:ring-red-500/30 focus:border-red-500`
    : `${base} border-[var(--border)] hover:border-[var(--accent)]/50`;
}

const CharCount: FC<{ current: number; max: number }> = ({ current, max }) => (
  <div className="mt-1 text-right">
    <span className={`text-[10px] font-mono ${current > max * 0.9 ? 'text-amber-500' : 'text-[var(--text-muted)]'}`}>
      {current.toLocaleString()}/{max.toLocaleString()}
    </span>
  </div>
);

export default SellerSettingsPage;
