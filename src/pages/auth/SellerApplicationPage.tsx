import { type FC, useCallback, useEffect, useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { useAuth } from '../../contexts/AuthContext';
import { getCurrentSellerApplication, submitSellerApplication, type SellerApplication } from '../../services/sellerApplicationApi';
import './SellerApplicationPage.css';

const SellerApplicationPage: FC = () => {
  const { user, refreshAuth } = useAuth();
  const [application, setApplication] = useState<SellerApplication | null>(null);
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState('');
  const [phoneNumber, setPhoneNumber] = useState(user?.contact_number ?? '');
  const [idDocument, setIdDocument] = useState<File | null>(null);
  const [phoneError, setPhoneError] = useState('');
  const [documentError, setDocumentError] = useState('');

  const refreshApplication = useCallback(async () => {
    const result = await getCurrentSellerApplication();
    setApplication(result.application);
    if (result.application?.status === 'approved' && user?.role !== 'seller') {
      await refreshAuth();
    }
  }, [refreshAuth, user?.role]);

  useEffect(() => {
    let active = true;
    const loadApplication = async () => {
      try {
        const result = await getCurrentSellerApplication();
        if (!active) return;
        setApplication(result.application);
        if (result.application?.status === 'approved' && user?.role !== 'seller') {
          await refreshAuth();
        }
      } catch (reason: unknown) {
        if (active) setError(reason instanceof Error ? reason.message : 'Could not load your application.');
      } finally {
        if (active) setLoading(false);
      }
    };
    void loadApplication();
    return () => { active = false; };
  }, [refreshAuth, user?.role]);

  const apply = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const normalizedPhone = phoneNumber.trim();
    const validPhone = /^(?:\+?63|0)9\d{9}$/.test(normalizedPhone);
    const extension = idDocument?.name.split('.').pop()?.toLowerCase();
    const validDocument = !!idDocument
      && ['jpg', 'jpeg', 'png'].includes(extension ?? '')
      && idDocument.size > 0
      && idDocument.size <= 5 * 1024 * 1024;

    setPhoneError(validPhone ? '' : 'Enter a valid Philippine mobile number (e.g. 09171234567 or +639171234567).');
    setDocumentError(validDocument ? '' : 'Choose a valid JPG, JPEG, or PNG image up to 5 MB.');
    if (!validPhone || !idDocument || !validDocument) return;

    setSubmitting(true);
    setError('');
    try {
      await submitSellerApplication(normalizedPhone, idDocument);
      await refreshApplication();
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : 'Could not submit your application.');
    } finally {
      setSubmitting(false);
    }
  };

  const canApply = !loading && user?.role === 'customer' && user.is_verified
    && application?.status !== 'pending' && application?.status !== 'approved';

  return (
    <main className="seller-app-page">
      <div className="seller-app-shell">
        <header className="seller-app-heading">
          <div className="seller-app-heading-copy">
            <span className="seller-app-kicker"><BookIcon /> Bookify Seller Program</span>
            <h1>Bring your books to Bookify.</h1>
            <p>Apply for seller access with your contact number and a photo of your government-issued ID. Our team will review your details before enabling listings.</p>
          </div>
          <div className="seller-app-heading-aside" aria-label="Seller application requirements">
            <span className="seller-app-requirement-number">02</span>
            <span><strong>Details to submit</strong><small>Contact number · Photo ID</small></span>
          </div>
        </header>

        <div className="seller-app-layout">
          <section className="seller-app-card" aria-labelledby="seller-application-form-title">
            <div className="seller-app-card-heading">
              <div>
                <span className="seller-app-section-label">Application</span>
                <h2 id="seller-application-form-title">Your seller details</h2>
                <p>Use information you can verify if our team needs to follow up.</p>
              </div>
              {application && <StatusBadge status={loading ? 'loading' : application.status} />}
            </div>

            {application && (
              <div className={`seller-app-status seller-app-status-${application.status}`} role="status">
                <StatusIcon status={application.status} />
                <div>
                  <strong>{statusHeading(application.status)}</strong>
                  <p>{statusMessage(application.status)}</p>
                  <small>Submitted {formatDate(application.applied_at)}{application.reviewed_at ? ` · reviewed ${formatDate(application.reviewed_at)}` : ''}</small>
                  {application.status === 'rejected' && (
                    <Link className="seller-app-inbox-link" to="/dashboard">Open your dashboard inbox <ArrowIcon /></Link>
                  )}
                  {application.status === 'approved' && (
                    <Link className="seller-app-inbox-link" to="/seller/overview">Open your seller dashboard <ArrowIcon /></Link>
                  )}
                </div>
              </div>
            )}

            {error && <p className="seller-app-error" role="alert">{error}</p>}

            {canApply && (
              <form onSubmit={apply} noValidate className="seller-app-form">
                <div className="seller-app-field-grid">
                  <section className="seller-app-field-group" aria-labelledby="seller-contact-title">
                    <div className="seller-app-field-heading">
                      <span>01</span>
                      <div><h3 id="seller-contact-title">Contact information</h3><p>We’ll use this number if the review team needs to reach you.</p></div>
                    </div>
                    <label htmlFor="seller-phone-number">Philippine mobile number <span aria-hidden="true">*</span></label>
                    <input
                      id="seller-phone-number"
                      name="phone_number"
                      type="tel"
                      autoComplete="tel"
                      maxLength={20}
                      required
                      value={phoneNumber}
                      onChange={(event) => { setPhoneNumber(event.target.value); setPhoneError(''); }}
                      placeholder="09171234567 or +639171234567"
                      aria-invalid={!!phoneError}
                      aria-describedby={phoneError ? 'seller-phone-error seller-phone-help' : 'seller-phone-help'}
                    />
                    <small id="seller-phone-help" className="seller-app-help">Enter a valid Philippine mobile number.</small>
                    {phoneError && <small id="seller-phone-error" className="seller-app-field-error" role="alert">{phoneError}</small>}
                  </section>

                  <section className="seller-app-field-group" aria-labelledby="seller-document-title">
                    <div className="seller-app-field-heading">
                      <span>02</span>
                      <div><h3 id="seller-document-title">Identity document</h3><p>A clear image helps us verify your seller application.</p></div>
                    </div>
                    <label htmlFor="seller-id-document">Government-issued ID <span aria-hidden="true">*</span></label>
                    <input
                      id="seller-id-document"
                      className="seller-app-file-input"
                      name="id_document"
                      type="file"
                      accept=".jpg,.jpeg,.png,image/jpeg,image/png"
                      required
                      onChange={(event) => { setIdDocument(event.target.files?.[0] ?? null); setDocumentError(''); }}
                      aria-invalid={!!documentError}
                      aria-describedby={documentError ? 'seller-id-error seller-id-help' : 'seller-id-help'}
                    />
                    <small id="seller-id-help" className="seller-app-help">JPG or PNG · Up to 5 MB. A National ID is recommended.</small>
                    {idDocument && <small className="seller-app-file-name">Selected: {idDocument.name}</small>}
                    {documentError && <small id="seller-id-error" className="seller-app-field-error" role="alert">{documentError}</small>}
                  </section>
                </div>

                <div className="seller-app-form-footer">
                  <p><ShieldIcon /> Your ID is stored securely and used only for application review.</p>
                  <button className="seller-app-submit" type="submit" disabled={submitting}>
                    {submitting ? 'Submitting…' : application?.status === 'rejected' ? 'Apply again' : 'Submit application'}
                    {!submitting && <ArrowIcon />}
                  </button>
                </div>
              </form>
            )}

            {!loading && user?.role === 'customer' && !user.is_verified && (
              <div className="seller-app-verification-notice">
                <ShieldIcon />
                <p>Verify your email before applying. <Link to="/resend-verification">Verify your account</Link></p>
              </div>
            )}
            {loading && <div className="seller-app-loading" role="status">Loading your application status…</div>}
            {!loading && user?.role !== 'customer' && application?.status !== 'approved' && (
              <div className="seller-app-verification-notice"><ShieldIcon /><p>Seller applications are available to verified customer accounts.</p></div>
            )}
          </section>

          <aside className="seller-app-sidebar">
            <section className="seller-app-next-card">
              <span className="seller-app-section-label">What happens next</span>
              <h2>A quick review, then you’re ready to list.</h2>
              <ol>
                <li><span>1</span><p>Send your contact number and ID photo.</p></li>
                <li><span>2</span><p>Bookify staff reviews your application.</p></li>
                <li><span>3</span><p>Approved sellers can start listing books.</p></li>
              </ol>
              <div className="seller-app-help-note"><BookIcon /><p>Questions about your account? Visit your <Link to="/account">account page</Link>.</p></div>
            </section>
            {user && <p className="seller-app-account-note">Applying as <strong>{user.email}</strong></p>}
          </aside>
        </div>
      </div>
    </main>
  );
};

type Status = SellerApplication['status'] | 'loading';

function statusHeading(status: SellerApplication['status']): string {
  if (status === 'pending') return 'Your application is being reviewed';
  if (status === 'approved') return 'You’re approved to sell';
  return 'Your application needs another try';
}

function statusMessage(status: SellerApplication['status']): string {
  if (status === 'pending') return 'We’ll update your Bookify notifications when the review is complete.';
  if (status === 'approved') return 'Your seller access is ready. Open your seller dashboard to get started.';
  return 'We sent the review feedback to your dashboard notifications. You can review it there before reapplying.';
}

function formatDate(value: string): string {
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? value : date.toLocaleDateString('en-PH', { year: 'numeric', month: 'short', day: 'numeric' });
}

const StatusBadge: FC<{ status: Status }> = ({ status }) => (
  <span className={`seller-app-status-badge seller-app-status-badge-${status}`}>
    <span aria-hidden="true" />{status === 'loading' ? 'Loading' : status}
  </span>
);

const StatusIcon: FC<{ status: SellerApplication['status'] }> = ({ status }) => (
  <span className="seller-app-status-icon" aria-hidden="true">
    {status === 'pending' ? <ClockIcon /> : status === 'approved' ? <CheckIcon /> : <InfoIcon />}
  </span>
);

const BookIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M4 5.5A2.5 2.5 0 0 1 6.5 3H20v16H6.5A2.5 2.5 0 0 0 4 21.5z" /><path d="M4 5.5v16M8 7h8M8 10h8" /></svg>;
const ArrowIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6" /></svg>;
const ShieldIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M12 22s8-4 8-11V5l-8-3-8 3v6c0 7 8 11 8 11Z" /><path d="m9 12 2 2 4-4" /></svg>;
const ClockIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 7v5l3 2" /></svg>;
const CheckIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="m5 12 4 4L19 6" /></svg>;
const InfoIcon: FC = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 11v5M12 8h.01" /></svg>;

export default SellerApplicationPage;
