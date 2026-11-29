<?php
declare(strict_types=1);

function privateAvatarSchemaReady(PDO $db): bool {
    $stmt = $db->prepare(
        "SELECT COUNT(*) FROM information_schema.COLUMNS
         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'users' AND COLUMN_NAME = 'avatar_key'"
    );
    $stmt->execute();
    return (int) $stmt->fetchColumn() === 1;
}

function sellerPrimaryLocationSchemaReady(PDO $db): bool {
    $stmt = $db->prepare(
        "SELECT COUNT(*) FROM information_schema.COLUMNS
         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'seller_profiles'
           AND COLUMN_NAME = 'primary_fulfillment_location_id'"
    );
    $stmt->execute();
    return (int) $stmt->fetchColumn() === 1;
}

function privateAvatarUrl(?string $avatarKey): ?string {
    if ($avatarKey === null || preg_match('/^[a-f0-9]{48}\.(?:jpg|png|webp)$/D', $avatarKey) !== 1) return null;
    $version = substr(hash('sha256', $avatarKey), 0, 12);
    return '/backend/controllers/AuthController.php?action=avatar-image&v=' . $version;
}

function privateAvatarPath(string $avatarKey): ?string {
    if (preg_match('/^[a-f0-9]{48}\.(?:jpg|png|webp)$/D', $avatarKey) !== 1) return null;
    return dirname(__DIR__, 2) . '/uploads/private-avatars/' . $avatarKey;
}

function removePrivateAvatarFile(?string $avatarKey): void {
    if ($avatarKey === null) return;
    $path = privateAvatarPath($avatarKey);
    if ($path !== null && is_file($path)) @unlink($path);
}

function requireSellerPrimaryLocationSchema(PDO $db): void {
    if (!sellerPrimaryLocationSchemaReady($db)) {
        errorResponse(
            'Apply the seller primary pickup and account avatar migration before enabling this setting.',
            503,
            ['code' => 'migration_required']
        );
    }
}
