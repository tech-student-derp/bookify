<?php
/**
 * Bookify — Auth Controller
 * Handles register, login, logout, verify-email, resend-verification, me
 */
declare(strict_types=1);

// Start output buffering to prevent accidental PHP output from breaking JSON responses
ob_start();

require_once __DIR__ . '/../config/env.php';
require_once __DIR__ . '/../utils/response.php';
require_once __DIR__ . '/../config/session.php';
require_once __DIR__ . '/../config/database.php';
require_once __DIR__ . '/../config/mail.php';
require_once __DIR__ . '/../utils/validation.php';
require_once __DIR__ . '/../utils/csrf.php';
require_once __DIR__ . '/../utils/audit.php';
require_once __DIR__ . '/../utils/verification_rate_limit.php';
require_once __DIR__ . '/../utils/turnstile.php';
require_once __DIR__ . '/../utils/email_otp.php';
require_once __DIR__ . '/../utils/private_avatars.php';
require_once __DIR__ . '/../middleware/auth.php';

// Configure error logging and handlers to keep API output pure JSON
set_error_handler(function (int $errno, string $errstr, string $errfile, int $errline): bool {
    if (!(error_reporting() & $errno)) {
        return false;
    }
    error_log("PHP Error [{$errno}]: {$errstr} in {$errfile} on line {$errline}");
    return true; // Suppress PHP HTML error output
});

set_exception_handler(function (Throwable $e): void {
    error_log('Uncaught Exception: ' . $e->getMessage() . "\n" . $e->getTraceAsString());
    errorResponse('An internal server error occurred. Please try again later.', 500);
});

register_shutdown_function(function (): void {
    $error = error_get_last();
    if ($error !== null && in_array($error['type'], [E_ERROR, E_PARSE, E_CORE_ERROR, E_COMPILE_ERROR], true)) {
        while (ob_get_level() > 0) {
            ob_end_clean();
        }
        error_log("PHP Fatal Error [{$error['type']}]: {$error['message']} in {$error['file']} on line {$error['line']}");
        http_response_code(500);
        header('Content-Type: application/json; charset=utf-8');
        echo json_encode([
            'success' => false,
            'message' => 'A fatal server error occurred.',
        ], JSON_UNESCAPED_UNICODE);
    }
});

// ── CORS ──────────────────────────────────────────────────────────────────────
$allowedOrigin = $_ENV['APP_URL'] ?? 'http://localhost:5173';
header("Access-Control-Allow-Origin: {$allowedOrigin}");
header('Access-Control-Allow-Credentials: true');
header('Access-Control-Allow-Methods: GET, POST, OPTIONS');
header('Access-Control-Allow-Headers: Content-Type, X-CSRF-Token');

if ($_SERVER['REQUEST_METHOD'] === 'OPTIONS') {
    http_response_code(204);
    exit;
}

$action = $_GET['action'] ?? '';

try {
    match ($action) {
        'csrf'                => handleCsrf(),
        'register'            => handleRegister(),
        'login'               => handleLogin(),
        'logout'              => handleLogout(),
        'verify'              => handleVerifyEmail(),
        'resend-verification' => handleResendVerification(),
        'me'                  => handleMe(),
        'update-profile'      => handleUpdateProfile(),
        'upload-avatar'       => handleUploadAvatar(),
        'remove-avatar'       => handleRemoveAvatar(),
        'avatar-image'        => handleAvatarImage(),
        'change-password'     => handleChangePassword(),
        'create-staff'        => handleCreateStaff(),
        'list-staff'          => handleListStaff(),
        default               => errorResponse('Unknown action.', 404),
    };
} catch (PDOException $e) {
    error_log('Database query error: ' . $e->getMessage() . "\n" . $e->getTraceAsString());
    errorResponse('A database error occurred. Please try again later.', 500);
} catch (Throwable $e) {
    error_log('Unhandled action error: ' . $e->getMessage() . "\n" . $e->getTraceAsString());
    errorResponse('An unexpected server error occurred.', 500);
}

// ── Handlers ──────────────────────────────────────────────────────────────────

function handleCsrf(): never {
    requireMethod('GET');
    successResponse(['csrf_token' => generateCsrfToken()]);
}

// ── Register ──────────────────────────────────────────────────────────────────
function handleRegister(): never {
    requireMethod('POST');

    if (!validateCsrfToken()) {
        errorResponse('Invalid or missing CSRF token.', 403);
    }

    $body = getJsonBody();

    $db = getDB();
    if (!allowVerificationRequest($db)) {
        errorResponse('Too many account or verification requests. Please try again later.', 429);
    }

    $turnstileToken = is_string($body['turnstile_token'] ?? null) ? $body['turnstile_token'] : '';
    if ($turnstileToken === '') {
        errorResponse('Complete the bot check and try again.', 422, ['code' => 'captcha_required']);
    }

    $captchaStatus = verifyTurnstileToken($turnstileToken, $_SERVER['REMOTE_ADDR'] ?? null);
    if ($captchaStatus === 'unavailable') {
        errorResponse('Bot protection is temporarily unavailable. Please try again later.', 503, ['code' => 'captcha_unavailable']);
    }
    if ($captchaStatus !== 'valid') {
        errorResponse('The bot check expired or could not be verified. Please complete it again.', 422, ['code' => 'captcha_invalid']);
    }

    $firstName     = sanitizeString($body['first_name']     ?? '');
    $lastName      = sanitizeString($body['last_name']      ?? '');
    $email         = sanitizeString($body['email']          ?? '');
    $password      = $body['password']         ?? '';
    $confirmPass   = $body['confirm_password'] ?? '';
    $contactNumber = sanitizeString($body['contact_number'] ?? '');

    // ── Validate fields ───────────────────────────────────────────────────
    $errors = [];

    if ($firstName === '') $errors['first_name'] = 'First name is required.';
    if ($lastName  === '') $errors['last_name']  = 'Last name is required.';

    if ($email === '') {
        $errors['email'] = 'Email address is required.';
    } elseif (!isValidEmail($email)) {
        $errors['email'] = 'Enter a valid email address.';
    }

    if ($password === '') {
        $errors['password'] = 'Password is required.';
    } elseif (!isValidPassword($password)) {
        $errors['password'] = 'Password must be at least 8 characters and include uppercase, lowercase, a number, and a special character.';
    }

    if ($confirmPass === '') {
        $errors['confirm_password'] = 'Please confirm your password.';
    } elseif ($password !== $confirmPass) {
        $errors['confirm_password'] = 'Passwords do not match.';
    }

    if ($contactNumber !== '' && !isValidPhoneNumber($contactNumber)) {
        $errors['contact_number'] = 'Enter a valid Philippine mobile number (e.g. 09XXXXXXXXX).';
    }

    if (!empty($errors)) {
        errorResponse('Please correct the highlighted fields.', 422, ['errors' => $errors]);
    }

    // ── Duplicate email check ─────────────────────────────────────────────
    $stmt = $db->prepare('SELECT id FROM users WHERE email = ? LIMIT 1');
    $stmt->execute([$email]);

    if ($stmt->fetch()) {
        errorResponse('An account with this email address already exists.', 409, [
            'errors' => ['email' => 'This email is already registered.'],
        ]);
    }

    // ── Create account ────────────────────────────────────────────────────
    $passwordHash = password_hash($password, PASSWORD_BCRYPT, ['cost' => 12]);

    // Role is ALWAYS 'customer' — never trusted from the client.
    $role = 'customer';

    $otp = generateEmailOtp();
    $stmt = $db->prepare(
        'INSERT INTO users
            (first_name, last_name, email, password_hash, contact_number, role,
             is_verified, verification_token, verification_token_expires_at, created_at)
         VALUES (?, ?, ?, ?, ?, ?, 0, ?, DATE_ADD(NOW(), INTERVAL 30 MINUTE), NOW())'
    );
    $stmt->execute([
        $firstName,
        $lastName,
        $email,
        $passwordHash,
        $contactNumber !== '' ? $contactNumber : null,
        $role,
        $otp['hash'],
    ]);

    $userId = (int) $db->lastInsertId();

    // ── Send verification email ───────────────────────────────────────────
    if (!sendVerificationEmail($email, "{$firstName} {$lastName}", $otp['code'])) {
        $clearToken = $db->prepare('UPDATE users SET verification_token = NULL, verification_token_expires_at = NULL, verification_attempts = 0 WHERE id = ? AND verification_token = ?');
        $clearToken->execute([$userId, $otp['hash']]);
        errorResponse(
            'Your account was created, but Bookify could not send the verification email. Please request a new code.',
            503,
            ['code' => 'verification_delivery_failed', 'email' => $email]
        );
    }

    successResponse([
        'message' => 'Registration successful. Please check your email to verify your account.',
        'user_id' => $userId,
    ], 201);
}

// ── Login ─────────────────────────────────────────────────────────────────────
function handleLogin(): never {
    requireMethod('POST');

    if (!validateCsrfToken()) {
        errorResponse('Invalid or missing CSRF token.', 403);
    }

    $body     = getJsonBody();
    $email    = sanitizeString($body['email']    ?? '');
    $password = $body['password'] ?? '';

    if ($email === '' || $password === '') {
        errorResponse('Email and password are required.', 422);
    }

    if (!isValidEmail($email)) {
        errorResponse('Invalid credentials.', 401);
    }

    $db   = getDB();
    $statusSelect = hasAccountStatusColumn($db) ? ', account_status' : '';
    $avatarSelect = privateAvatarSchemaReady($db) ? ', avatar_key' : '';
    $stmt = $db->prepare(
        'SELECT id, first_name, last_name, email, password_hash,
                role, is_verified, contact_number' . $statusSelect . $avatarSelect . '
         FROM users WHERE email = ? LIMIT 1'
    );
    $stmt->execute([$email]);
    $user = $stmt->fetch();

    // Constant-time comparison even on user-not-found
    $dummyHash = '$2y$12$invalidhashusedfortimingprotection000000000000000000000';
    $hashToVerify = $user ? $user['password_hash'] : $dummyHash;

    if (!$user || !password_verify($password, $hashToVerify)) {
        errorResponse('Invalid email address or password.', 401);
    }
    if (($user['account_status'] ?? 'active') !== 'active') {
        errorResponse('This account is suspended. Contact Bookify support for assistance.', 403);
    }
    if (!(bool) $user['is_verified']) {
        errorResponse(
            'Verify your email address before signing in. You can request another verification code below.',
            403,
            ['code' => 'email_unverified', 'email' => $email]
        );
    }

    // Regenerate session ID after successful login (session fixation protection)
    session_regenerate_id(true);

    $_SESSION['user_id']        = $user['id'];
    $_SESSION['email']          = $user['email'];
    $_SESSION['role']           = $user['role'];
    $_SESSION['is_verified']    = (bool) $user['is_verified'];
    $_SESSION['first_name']     = $user['first_name'];
    $_SESSION['last_name']      = $user['last_name'];
    $_SESSION['contact_number'] = $user['contact_number'];

    successResponse([
        'message' => 'Login successful.',
        'user'    => [
            'id'             => $user['id'],
            'first_name'     => $user['first_name'],
            'last_name'      => $user['last_name'],
            'email'          => $user['email'],
            'role'           => $user['role'],
            'is_verified'    => (bool) $user['is_verified'],
            'contact_number' => $user['contact_number'],
            'avatar_url'     => privateAvatarUrl($user['avatar_key'] ?? null),
        ],
    ]);
}

// ── Logout ────────────────────────────────────────────────────────────────────
function handleLogout(): never {
    requireMethod('POST');

    // Destroy everything in the session
    $_SESSION = [];

    if (ini_get('session.use_cookies')) {
        $params = session_get_cookie_params();
        setcookie(
            session_name(),
            '',
            [
                'expires'  => time() - 42000,
                'path'     => $params['path'],
                'domain'   => $params['domain'],
                'secure'   => $params['secure'],
                'httponly' => $params['httponly'],
                'samesite' => $params['samesite'],
            ]
        );
    }

    session_destroy();
    successResponse(['message' => 'You have been logged out.']);
}

// ── Verify email ──────────────────────────────────────────────────────────────
function handleVerifyEmail(): never {
    requireMethod('POST');

    if (!validateCsrfToken()) {
        errorResponse('Invalid or missing CSRF token.', 403);
    }

    $body = getJsonBody();
    $code = is_string($body['otp'] ?? null) ? trim($body['otp']) : '';
    $email = sanitizeString($body['email'] ?? '');

    if (!preg_match('/^\d{6}$/D', $code) || !isValidEmail($email)) {
        errorResponse('Enter your email address and the six-digit verification code.', 422);
    }

    $db   = getDB();
    $db->beginTransaction();
    try {
      $stmt = $db->prepare(
        'SELECT id, is_verified, verification_token, verification_attempts,
                verification_token_expires_at,
                (verification_token_expires_at > NOW()) AS token_is_valid
         FROM users
         WHERE email = ? LIMIT 1 FOR UPDATE'
      );
      $stmt->execute([$email]);
      $user = $stmt->fetch();

      if (!$user) {
        $db->commit();
        errorResponse('The verification code is invalid or unavailable. Request a new code if needed.', 400);
      }

      if ((bool) $user['is_verified']) {
        $db->commit();
        successResponse(['message' => 'Your email is already verified. You can log in.']);
      }

      if (empty($user['verification_token'])) {
        $db->commit();
        errorResponse('The verification code is invalid or unavailable. Request a new code if needed.', 400);
      }

      if (empty($user['token_is_valid'])) {
        $clear = $db->prepare('UPDATE users SET verification_token = NULL, verification_token_expires_at = NULL, verification_attempts = 0 WHERE id = ?');
        $clear->execute([$user['id']]);
        $db->commit();
        errorResponse('This verification code has expired. Please request a new one.', 410);
      }

      if ((int) $user['verification_attempts'] >= EMAIL_OTP_MAX_ATTEMPTS) {
        $clear = $db->prepare('UPDATE users SET verification_token = NULL, verification_token_expires_at = NULL, verification_attempts = 0 WHERE id = ?');
        $clear->execute([$user['id']]);
        $db->commit();
        errorResponse('Too many incorrect codes. Request a new verification code.', 429);
      }

      if (!verifyEmailOtp($code, (string) $user['verification_token'])) {
        $attempts = (int) $user['verification_attempts'] + 1;
        if ($attempts >= EMAIL_OTP_MAX_ATTEMPTS) {
          $update = $db->prepare('UPDATE users SET verification_token = NULL, verification_token_expires_at = NULL, verification_attempts = 0 WHERE id = ?');
          $update->execute([$user['id']]);
          $db->commit();
          errorResponse('Too many incorrect codes. Request a new verification code.', 429);
        }
        $update = $db->prepare('UPDATE users SET verification_attempts = ? WHERE id = ?');
        $update->execute([$attempts, $user['id']]);
        $db->commit();
        errorResponse('That verification code is incorrect. Please try again.', 400);
      }

      // Mark verified and consume the OTP atomically.
      $stmt = $db->prepare(
        'UPDATE users
         SET is_verified = 1, verification_token = NULL,
             verification_token_expires_at = NULL, verification_attempts = 0,
             verified_at = NOW()
         WHERE id = ? AND is_verified = 0'
      );
      $stmt->execute([$user['id']]);
      if ($stmt->rowCount() !== 1) {
        $db->rollBack();
        errorResponse('The verification code is invalid or unavailable.', 400);
      }
      $db->commit();
    } catch (Throwable $e) {
      if ($db->inTransaction()) $db->rollBack();
      throw $e;
    }

    successResponse(['message' => 'Email verified successfully. You can now log in.']);
}

// ── Resend verification ───────────────────────────────────────────────────────
function handleResendVerification(): never {
    requireMethod('POST');

    if (!validateCsrfToken()) {
        errorResponse('Invalid or missing CSRF token.', 403);
    }

    $body  = getJsonBody();
    $email = sanitizeString($body['email'] ?? '');

    if ($email === '' || !isValidEmail($email)) {
        errorResponse('Enter a valid email address.', 422);
    }

    $db = getDB();
    if (!allowVerificationRequest($db)) {
        errorResponse('Too many verification requests. Please try again later.', 429);
    }

    $genericMessage = 'If an account exists for this address and is eligible, the request has been processed. Check your inbox later; if no message arrives, try again.';
    $stmt = $db->prepare('SELECT id, first_name, last_name, is_verified FROM users WHERE email = ? LIMIT 1');
    $stmt->execute([$email]);
    $user = $stmt->fetch();

    // Keep unknown, verified, and cooldown responses indistinguishable.
    if (!$user || (bool) $user['is_verified']) {
        successResponse(['message' => $genericMessage]);
    }

    $db->beginTransaction();
    try {
        $lock = $db->prepare(
            'SELECT resend_requested_at,
                    (resend_requested_at > DATE_SUB(NOW(), INTERVAL 60 SECOND)) AS cooldown_active
             FROM users WHERE id = ? FOR UPDATE'
        );
        $lock->execute([$user['id']]);
        $rateRow = $lock->fetch();
        if (!empty($rateRow['cooldown_active'])) {
            $db->commit();
            successResponse(['message' => $genericMessage]);
        }

        $otp = generateEmailOtp();
        $update = $db->prepare(
            'UPDATE users SET verification_token = ?, verification_token_expires_at = DATE_ADD(NOW(), INTERVAL 30 MINUTE), verification_attempts = 0, resend_requested_at = NOW() WHERE id = ?'
        );
        $update->execute([$otp['hash'], $user['id']]);
        $db->commit();
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }

    $sent = sendVerificationEmail($email, "{$user['first_name']} {$user['last_name']}", $otp['code']);
    if (!$sent) {
        $clear = $db->prepare('UPDATE users SET verification_token = NULL, verification_token_expires_at = NULL, verification_attempts = 0 WHERE id = ? AND verification_token = ?');
        $clear->execute([$user['id'], $otp['hash']]);
    }

    // Same response for all account states; transport rejection is not reported
    // as delivery, and the attempted token is invalidated on failure.
    successResponse(['message' => $genericMessage]);
}

// ── Me (current session) ──────────────────────────────────────────────────────
function handleMe(): never {
    requireMethod('GET');

    if (empty($_SESSION['user_id'])) {
        successResponse(['authenticated' => false, 'user' => null]);
    }

    $db   = getDB();
    $statusSelect = hasAccountStatusColumn($db) ? ', account_status' : '';
    $avatarSelect = privateAvatarSchemaReady($db) ? ', avatar_key' : '';
    $stmt = $db->prepare(
        'SELECT id, first_name, last_name, email, role, is_verified, contact_number, created_at' . $statusSelect . $avatarSelect . '
         FROM users WHERE id = ? LIMIT 1'
    );
    $stmt->execute([$_SESSION['user_id']]);
    $user = $stmt->fetch();

    if (!$user) {
        $_SESSION = [];
        successResponse(['authenticated' => false, 'user' => null]);
    }
    if (($user['account_status'] ?? 'active') !== 'active') {
        $_SESSION = [];
        successResponse(['authenticated' => false, 'user' => null]);
    }

    $_SESSION['first_name']     = $user['first_name'];
    $_SESSION['last_name']      = $user['last_name'];
    $_SESSION['email']          = $user['email'];
    $_SESSION['role']           = $user['role'];
    $_SESSION['is_verified']    = (bool) $user['is_verified'];
    $_SESSION['contact_number'] = $user['contact_number'];

    successResponse([
        'authenticated' => true,
        'user' => [
            'id'             => (int) $user['id'],
            'first_name'     => $user['first_name'],
            'last_name'      => $user['last_name'],
            'email'          => $user['email'],
            'role'           => $user['role'],
            'is_verified'    => (bool) $user['is_verified'],
            'contact_number' => $user['contact_number'],
            'created_at'     => $user['created_at'],
            'avatar_url'     => privateAvatarUrl($user['avatar_key'] ?? null),
        ],
    ]);
}

// ── Update Profile ────────────────────────────────────────────────────────────
function handleUpdateProfile(): never {
    requireMethod('POST');
    requireAuth();

    if (!validateCsrfToken()) {
        errorResponse('Invalid or missing CSRF token.', 403);
    }

    $body          = getJsonBody();
    $firstName     = sanitizeString($body['first_name'] ?? '');
    $lastName      = sanitizeString($body['last_name'] ?? '');
    $contactNumber = sanitizeString($body['contact_number'] ?? '');

    $errors = [];
    if ($firstName === '') $errors['first_name'] = 'First name is required.';
    if ($lastName === '')  $errors['last_name']  = 'Last name is required.';

    if ($contactNumber !== '' && !isValidPhoneNumber($contactNumber)) {
        $errors['contact_number'] = 'Enter a valid Philippine mobile number (e.g. 09XXXXXXXXX).';
    }

    if (!empty($errors)) {
        errorResponse('Please correct the highlighted fields.', 422, ['errors' => $errors]);
    }

    $db = getDB();
    requireActiveAccount($db);
    $stmt = $db->prepare('UPDATE users SET first_name = ?, last_name = ?, contact_number = ? WHERE id = ?');
    $stmt->execute([
        $firstName,
        $lastName,
        $contactNumber !== '' ? $contactNumber : null,
        $_SESSION['user_id'],
    ]);

    $_SESSION['first_name']     = $firstName;
    $_SESSION['last_name']      = $lastName;
    $_SESSION['contact_number'] = $contactNumber !== '' ? $contactNumber : null;

    $avatarKey = null;
    if (privateAvatarSchemaReady($db)) {
        $avatarStmt = $db->prepare('SELECT avatar_key FROM users WHERE id = ? LIMIT 1');
        $avatarStmt->execute([$_SESSION['user_id']]);
        $avatarKey = $avatarStmt->fetchColumn() ?: null;
    }

    successResponse([
        'message' => 'Profile updated successfully.',
        'user'    => [
            'id'             => (int) $_SESSION['user_id'],
            'first_name'     => $firstName,
            'last_name'      => $lastName,
            'email'          => $_SESSION['email'],
            'role'           => $_SESSION['role'],
            'is_verified'    => (bool) $_SESSION['is_verified'],
            'contact_number' => $contactNumber !== '' ? $contactNumber : null,
            'avatar_url'     => privateAvatarUrl(is_string($avatarKey) ? $avatarKey : null),
        ],
    ]);
}

// ── Change Password ───────────────────────────────────────────────────────────
function handleUploadAvatar(): never {
    requireMethod('POST');
    requireAuth();
    if (!validateCsrfToken()) errorResponse('Invalid or missing CSRF token.', 403);

    $db = getDB();
    requireActiveAccount($db);
    if (!privateAvatarSchemaReady($db)) {
        errorResponse('Apply the account avatar migration before uploading a profile picture.', 503, ['code' => 'migration_required']);
    }

    $upload = $_FILES['avatar'] ?? null;
    if (!is_array($upload) || ($upload['error'] ?? UPLOAD_ERR_NO_FILE) !== UPLOAD_ERR_OK || !is_string($upload['tmp_name'] ?? null)) {
        errorResponse('Choose a valid profile image to upload.', 422);
    }
    $temporaryPath = $upload['tmp_name'];
    $size = (int) ($upload['size'] ?? 0);
    if ($size < 1 || $size > 5 * 1024 * 1024 || !is_uploaded_file($temporaryPath)) {
        errorResponse('Profile images must be non-empty and no larger than 5 MB.', 422);
    }

    $finfo = new finfo(FILEINFO_MIME_TYPE);
    $mime = $finfo->file($temporaryPath);
    $extensions = ['image/jpeg' => 'jpg', 'image/png' => 'png', 'image/webp' => 'webp'];
    $image = @getimagesize($temporaryPath);
    if (!is_string($mime) || !isset($extensions[$mime]) || $image === false || ($image['mime'] ?? null) !== $mime) {
        errorResponse('Only valid JPEG, PNG, and WebP profile images are permitted.', 422);
    }
    $width = (int) ($image[0] ?? 0);
    $height = (int) ($image[1] ?? 0);
    if ($width < 1 || $height < 1 || $width > 5000 || $height > 5000 || $width * $height > 16_000_000) {
        errorResponse('The profile image dimensions are too large. Choose an image up to 16 megapixels.', 422);
    }

    $directory = dirname(__DIR__, 2) . '/uploads/private-avatars';
    if (!is_dir($directory) && !@mkdir($directory, 0700, true) && !is_dir($directory)) {
        errorResponse('Profile image storage is unavailable.', 500);
    }
    $avatarKey = bin2hex(random_bytes(24)) . '.' . $extensions[$mime];
    $newPath = privateAvatarPath($avatarKey);
    if ($newPath === null || !move_uploaded_file($temporaryPath, $newPath)) {
        errorResponse('The profile image could not be stored.', 500);
    }

    $oldKey = null;
    try {
        $db->beginTransaction();
        $current = $db->prepare('SELECT avatar_key FROM users WHERE id = ? FOR UPDATE');
        $current->execute([(int) $_SESSION['user_id']]);
        $oldKey = $current->fetchColumn();
        if ($oldKey === false) {
            throw new RuntimeException('The authenticated account no longer exists.');
        }
        $save = $db->prepare('UPDATE users SET avatar_key = ? WHERE id = ?');
        if (!$save->execute([$avatarKey, (int) $_SESSION['user_id']]) || $save->rowCount() !== 1) {
            throw new RuntimeException('The account avatar update did not affect exactly one account.');
        }
        $verify = $db->prepare('SELECT avatar_key FROM users WHERE id = ? LIMIT 1');
        $verify->execute([(int) $_SESSION['user_id']]);
        if ($verify->fetchColumn() !== $avatarKey) {
            throw new RuntimeException('The account avatar update could not be confirmed.');
        }
        if (!$db->commit()) {
            throw new RuntimeException('The account avatar transaction could not be committed.');
        }
    } catch (Throwable $error) {
        if ($db->inTransaction()) $db->rollBack();
        @unlink($newPath);
        throw $error;
    }
    removePrivateAvatarFile(is_string($oldKey) ? $oldKey : null);
    successResponse(['message' => 'Profile picture updated.', 'avatar_url' => privateAvatarUrl($avatarKey)]);
}

function handleRemoveAvatar(): never {
    requireMethod('POST');
    requireAuth();
    if (!validateCsrfToken()) errorResponse('Invalid or missing CSRF token.', 403);

    $db = getDB();
    requireActiveAccount($db);
    if (!privateAvatarSchemaReady($db)) {
        errorResponse('Apply the account avatar migration before managing a profile picture.', 503, ['code' => 'migration_required']);
    }

    $db->beginTransaction();
    try {
        $current = $db->prepare('SELECT avatar_key FROM users WHERE id = ? FOR UPDATE');
        $current->execute([$_SESSION['user_id']]);
        $oldKey = $current->fetchColumn();
        $clear = $db->prepare('UPDATE users SET avatar_key = NULL WHERE id = ?');
        $clear->execute([$_SESSION['user_id']]);
        $db->commit();
    } catch (Throwable $error) {
        if ($db->inTransaction()) $db->rollBack();
        throw $error;
    }
    removePrivateAvatarFile(is_string($oldKey) ? $oldKey : null);
    successResponse(['message' => 'Profile picture removed.', 'avatar_url' => null]);
}

function handleAvatarImage(): never {
    requireMethod('GET');
    requireAuth();
    $db = getDB();
    requireActiveAccount($db);
    if (!privateAvatarSchemaReady($db)) errorResponse('Profile picture storage is not configured.', 404);

    $stmt = $db->prepare('SELECT avatar_key FROM users WHERE id = ? LIMIT 1');
    $stmt->execute([$_SESSION['user_id']]);
    $avatarKey = $stmt->fetchColumn();
    $path = is_string($avatarKey) ? privateAvatarPath($avatarKey) : null;
    if ($path === null || !is_file($path)) errorResponse('Profile picture not found.', 404);

    $finfo = new finfo(FILEINFO_MIME_TYPE);
    $mime = $finfo->file($path);
    if (!in_array($mime, ['image/jpeg', 'image/png', 'image/webp'], true)) errorResponse('Profile picture not found.', 404);
    while (ob_get_level() > 0) ob_end_clean();
    header('Content-Type: ' . $mime);
    header('Content-Length: ' . (string) filesize($path));
    header('Cache-Control: private, max-age=3600');
    header('X-Content-Type-Options: nosniff');
    readfile($path);
    exit;
}

function handleChangePassword(): never {
    requireMethod('POST');
    requireAuth();

    if (!validateCsrfToken()) {
        errorResponse('Invalid or missing CSRF token.', 403);
    }

    $body            = getJsonBody();
    $currentPassword = is_string($body['current_password'] ?? null) ? $body['current_password'] : '';
    $newPassword     = is_string($body['new_password'] ?? null) ? $body['new_password'] : '';
    $confirmPassword = is_string($body['confirm_password'] ?? null) ? $body['confirm_password'] : '';

    $errors = [];
    if ($currentPassword === '') {
        $errors['current_password'] = 'Current password is required.';
    }

    if ($newPassword === '') {
        $errors['new_password'] = 'New password is required.';
    } elseif (!isValidPassword($newPassword)) {
        $errors['new_password'] = 'Password must be at least 8 characters and include uppercase, lowercase, a number, and a special character.';
    }

    if ($confirmPassword === '') {
        $errors['confirm_password'] = 'Please confirm your new password.';
    } elseif ($newPassword !== $confirmPassword) {
        $errors['confirm_password'] = 'Passwords do not match.';
    }

    if (!empty($errors)) {
        errorResponse('Please correct the highlighted fields.', 422, ['errors' => $errors]);
    }

    $db   = getDB();
    requireActiveAccount($db);
    $stmt = $db->prepare('SELECT password_hash FROM users WHERE id = ? LIMIT 1');
    $stmt->execute([$_SESSION['user_id']]);
    $user = $stmt->fetch();

    if (!$user || !password_verify($currentPassword, $user['password_hash'])) {
        errorResponse('Current password is incorrect.', 422, [
            'errors' => ['current_password' => 'Current password is incorrect.'],
        ]);
    }

    $newHash = password_hash($newPassword, PASSWORD_BCRYPT, ['cost' => 12]);
    $update  = $db->prepare('UPDATE users SET password_hash = ? WHERE id = ?');
    $update->execute([$newHash, $_SESSION['user_id']]);

    successResponse(['message' => 'Password changed successfully.']);
}

// ── Create Staff Account ──────────────────────────────────────────────────────
function handleCreateStaff(): never {
    requireMethod('POST');

    requireAuth();
    $db = getDB();
    requireDatabaseRole($db, 'admin');
    requireAuditSchema($db);
    if (!validateCsrfToken()) {
        errorResponse('Invalid or missing CSRF token.', 403);
    }

    $body          = getJsonBody();
    $firstName     = sanitizeString($body['first_name'] ?? '');
    $lastName      = sanitizeString($body['last_name'] ?? '');
    $email         = sanitizeString($body['email'] ?? '');
    $password      = $body['password'] ?? '';
    $contactNumber = sanitizeString($body['contact_number'] ?? '');

    $errors = [];
    if ($firstName === '') $errors['first_name'] = 'First name is required.';
    if ($lastName === '')  $errors['last_name']  = 'Last name is required.';

    if ($email === '') {
        $errors['email'] = 'Email address is required.';
    } elseif (!isValidEmail($email)) {
        $errors['email'] = 'Enter a valid email address.';
    }

    if ($password === '') {
        $errors['password'] = 'Password is required.';
    } elseif (!isValidPassword($password)) {
        $errors['password'] = 'Password must be at least 8 characters and include uppercase, lowercase, a number, and a special character.';
    }

    if ($contactNumber !== '' && !isValidPhoneNumber($contactNumber)) {
        $errors['contact_number'] = 'Enter a valid Philippine mobile number (e.g. 09XXXXXXXXX).';
    }

    if (!empty($errors)) {
        errorResponse('Please correct the highlighted fields.', 422, ['errors' => $errors]);
    }

    $stmt = $db->prepare('SELECT id FROM users WHERE email = ? LIMIT 1');
    $stmt->execute([$email]);
    if ($stmt->fetch()) {
        errorResponse('An account with this email address already exists.', 409, [
            'errors' => ['email' => 'This email is already registered.'],
        ]);
    }

    $passwordHash = password_hash($password, PASSWORD_BCRYPT, ['cost' => 12]);
    $insert = $db->prepare(
        'INSERT INTO users (first_name, last_name, email, password_hash, contact_number, role, is_verified, created_at)
         VALUES (?, ?, ?, ?, ?, "staff", 1, NOW())'
    );
    $db->beginTransaction();
    try {
    $insert->execute([
        $firstName,
        $lastName,
        $email,
        $passwordHash,
        $contactNumber !== '' ? $contactNumber : null,
    ]);

    $userId = (int) $db->lastInsertId();
    recordAdminAudit($db, (int) $_SESSION['user_id'], 'staff.create', 'user', $userId);
    $db->commit();
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }

    successResponse([
        'message' => 'Staff account created successfully.',
        'user_id' => $userId,
    ], 201);
}

// ── List Staff Accounts ───────────────────────────────────────────────────────
function handleListStaff(): never {
    requireMethod('GET');

    requireAuth();
    $db = getDB();
    requireDatabaseRole($db, 'admin');
    $statusColumn = hasAccountStatusColumn($db) ? ', account_status' : '';
    $stmt = $db->query('SELECT id, first_name, last_name, email, role, is_verified, contact_number, created_at' . $statusColumn . ' FROM users WHERE role = "staff" ORDER BY id DESC');
    $staff = $stmt->fetchAll();

    successResponse(['staff' => $staff]);
}
