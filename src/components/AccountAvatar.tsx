import { useState, type FC } from 'react';

interface AvatarIdentity { first_name?: string; last_name?: string; avatar_url?: string | null; }

interface AccountAvatarProps {
  user: AvatarIdentity | null;
  size?: 'compact' | 'small' | 'medium' | 'large';
  className?: string;
  avatarUrlOverride?: string | null;
  initialsOverride?: string;
}

const AccountAvatar: FC<AccountAvatarProps> = ({ user, size = 'small', className = '', avatarUrlOverride, initialsOverride }) => {
  const [failedAvatarUrl, setFailedAvatarUrl] = useState<string | null>(null);
  const avatarUrl = avatarUrlOverride === undefined ? user?.avatar_url || null : avatarUrlOverride;
  const initials = initialsOverride?.trim().toUpperCase()
    || `${user?.first_name?.trim().charAt(0) ?? ''}${user?.last_name?.trim().charAt(0) ?? ''}`.toUpperCase()
    || user?.first_name?.trim().slice(0, 2).toUpperCase()
    || 'U';

  return (
    <span className={`account-avatar account-avatar-${size}${className ? ` ${className}` : ''}`} aria-hidden="true">
      {avatarUrl && failedAvatarUrl !== avatarUrl
        ? <img src={avatarUrl} alt="" onError={() => setFailedAvatarUrl(avatarUrl)} />
        : <span className="account-avatar-fallback">{initials}</span>}
    </span>
  );
};

export default AccountAvatar;
