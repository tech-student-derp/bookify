import { getCsrfToken } from './authApi';
import { requirePersistedAvatarResponse, type AvatarUploadResponse } from '../utils/avatarUploadContract';

const AUTH_API = '/backend/controllers/AuthController.php';

type AvatarResponse = AvatarUploadResponse;

async function avatarRequest(action: 'upload-avatar' | 'remove-avatar', body?: FormData): Promise<AvatarResponse> {
  const response = await fetch(`${AUTH_API}?action=${action}`, {
    method: 'POST',
    credentials: 'include',
    headers: { Accept: 'application/json', 'X-CSRF-Token': await getCsrfToken() },
    body,
  });
  const data = await response.json() as AvatarResponse;
  if (!response.ok || !data.success) {
    throw new Error(data.message ?? 'The profile picture request failed.');
  }
  return data;
}

export function uploadAccountAvatar(file: File): Promise<AvatarResponse> {
  const body = new FormData();
  body.append('avatar', file);
  return avatarRequest('upload-avatar', body).then(requirePersistedAvatarResponse);
}

export function removeAccountAvatar(): Promise<AvatarResponse> {
  return avatarRequest('remove-avatar');
}
