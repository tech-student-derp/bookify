import { type FC, useEffect, useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import AccountAvatar from '../components/AccountAvatar';
import { MarketplaceBookCover } from '../components/MarketplaceProductDetail';
import { getPublicSeller, type PublicSellerResponse } from '../services/publicSellerApi';
const money = new Intl.NumberFormat('en-PH', { style: 'currency', currency: 'PHP' });

const PublicSellerPage: FC = () => {
  const { sellerId } = useParams();
  const [result, setResult] = useState<{ sellerId: string; data?: PublicSellerResponse; error?: string } | null>(null);
  const resultMatchesRoute = result !== null && result.sellerId === sellerId;
  const data = resultMatchesRoute ? result?.data ?? null : null;
  const error = resultMatchesRoute ? result?.error ?? '' : '';
  const loading = !result || result.sellerId !== sellerId;

  useEffect(() => {
    const controller = new AbortController();
    getPublicSeller(sellerId ?? '', controller.signal)
      .then((data) => setResult({ sellerId: sellerId ?? '', data }))
      .catch((err: unknown) => {
        if (err instanceof DOMException && err.name === 'AbortError') return;
        setResult({ sellerId: sellerId ?? '', error: err instanceof Error ? err.message : 'The seller profile could not be loaded.' });
      })
    return () => controller.abort();
  }, [sellerId]);

  return <main className="marketplace"><div className="marketplace-inner">
    <Link to="/books" className="market-back">← Back to all books</Link>
    {loading ? <div className="market-message" role="status">Loading seller profile...</div> : error ? <div className="market-message market-error" role="alert">{error}</div> : data ? <>
      <header className="public-seller-header">
        <div className="public-seller-banner" style={data.seller.banner_path ? { backgroundImage: `url("${data.seller.banner_path}")` } : undefined}>
          <div className="public-seller-identity">
            <AccountAvatar user={{ first_name: '', last_name: '', avatar_url: data.seller.avatar_url }} initialsOverride={data.seller.avatar_initials} size="large" />
            <div><span className="market-eyebrow">INDEPENDENT SELLER</span><h1>{data.seller.store_name || 'Seller store'}</h1></div>
          </div>
        </div>
        {data.seller.bio && <p>{data.seller.bio}</p>}
      </header>
      <section className="market-results"><div className="results-toolbar"><div><span className="market-eyebrow">AVAILABLE BOOKS</span><h2>Books from this store</h2></div></div>
        {data.books.length === 0 ? <div className="market-message">This seller has no publicly available books right now.</div> : <div className="book-grid">{data.books.map((book) => <Link to={`/books/${book.id}`} className="book-card" key={book.id}><MarketplaceBookCover book={book} /><div className="book-info"><div className="book-tags"><span>{book.condition}</span><span>{book.format}</span></div><h3>{book.title}</h3><p className="book-author">{book.author}</p><div className="book-meta"><span>{book.category}</span><strong>{money.format(book.price)}</strong></div><small>Sold by {book.seller_name}</small></div></Link>)}</div>}
      </section>
    </> : null}
  </div></main>;
};

export default PublicSellerPage;
