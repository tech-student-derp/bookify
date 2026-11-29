export interface AvatarUploadResponse {
  success: boolean;
  message?: string;
  avatar_url: string | null;
}

export function requirePersistedAvatarResponse(result: AvatarUploadResponse): AvatarUploadResponse {
  if (!result.success || typeof result.avatar_url !== 'string' || result.avatar_url.length === 0) {
    throw new Error('The server did not confirm that the profile picture was saved.');
  }
  return result;
}
