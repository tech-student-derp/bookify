export interface PublicSellerBook {
  id: number;
  title: string;
  author: string;
  category: string;
  format: string;
  condition: string;
  price: number;
  cover_url: string | null;
  seller_name: string;
}

export interface PublicSellerProfile {
  id: number;
  store_name: string;
  bio: string | null;
  banner_path: string | null;
  avatar_url: string | null;
  avatar_initials: string;
}

export interface PublicSellerResponse {
  seller: PublicSellerProfile;
  books: PublicSellerBook[];
  message?: string;
}

export async function getPublicSeller(sellerId: string, signal?: AbortSignal): Promise<PublicSellerResponse> {
  const params = new URLSearchParams({ seller_id: sellerId });
  const response = await fetch(`/backend/controllers/SellerStorefrontController.php?${params}`, {
    credentials: 'omit',
    headers: { Accept: 'application/json' },
    signal,
  });
  const data = await response.json() as PublicSellerResponse;
  if (!response.ok) throw new Error(data.message || (response.status === 404 ? 'Seller not found.' : 'The seller profile could not be loaded.'));
  return data;
}
