<?php
declare(strict_types=1);

/** Documented Bookify delivery policy: PHP 100 per order containing physical books. */
const BOOKIFY_PHYSICAL_DELIVERY_FEE_CENTS = 10000;

function checkoutMoneyToCents(mixed $value): ?int {
    if (!is_string($value) && !is_int($value)) return null;
    $raw = (string) $value;
    if (preg_match('/^(0|[1-9][0-9]{0,7})(?:\.([0-9]{1,2}))?$/D', $raw, $matches) !== 1) return null;
    $fraction = str_pad($matches[2] ?? '', 2, '0');
    return ((int) $matches[1] * 100) + (int) $fraction;
}

function checkoutCentsToMoney(int $cents): string {
    return intdiv($cents, 100) . '.' . str_pad((string) ($cents % 100), 2, '0', STR_PAD_LEFT);
}

function checkoutDeliveryFeeCents(bool $hasPhysicalItems): int {
    return $hasPhysicalItems ? BOOKIFY_PHYSICAL_DELIVERY_FEE_CENTS : 0;
}

/** Validate and normalize the recipient and delivery address stored on orders. */
function normalizeCheckoutAddress(mixed $raw): array {
    if (!is_array($raw)) return ['value' => [], 'errors' => ['address' => 'Enter delivery information.']];
    $limits = [
        'recipient_name' => 200,
        'recipient_phone' => 20,
        'address_line' => 255,
        'barangay' => 120,
        'city' => 120,
        'province' => 120,
        'region' => 120,
        'postal_code' => 12,
    ];
    $required = ['recipient_name', 'recipient_phone', 'address_line', 'barangay', 'city', 'province', 'region'];
    $value = [];
    $errors = [];
    foreach ($limits as $field => $limit) {
        $input = $raw[$field] ?? '';
        $normalized = is_string($input) ? trim(strip_tags($input)) : '';
        if (in_array($field, $required, true) && $normalized === '') {
            $errors[$field] = 'This field is required.';
        } elseif (mb_strlen($normalized) > $limit) {
            $errors[$field] = 'This field is too long.';
        }
        $value[$field] = $normalized === '' ? null : $normalized;
    }
    if (isset($value['recipient_phone']) && !isValidPhoneNumber((string) $value['recipient_phone'])) {
        $errors['recipient_phone'] = 'Enter a valid Philippine mobile number.';
    }
    $value['recipient_name'] = $value['recipient_name'] ?? '';
    $value['recipient_phone'] = $value['recipient_phone'] ?? '';
    foreach (['address_line', 'barangay', 'city', 'province', 'region'] as $field) {
        $value[$field] = $value[$field] ?? '';
    }
    return ['value' => $value, 'errors' => $errors];
}

/** Sum current-price snapshots with integer arithmetic; item rows need cents and quantity. */
function checkoutSubtotalCents(array $lines): ?int {
    $subtotal = 0;
    foreach ($lines as $line) {
        $unitCents = $line['unit_price_cents'] ?? null;
        $quantity = $line['quantity'] ?? null;
        if (!is_int($unitCents) || $unitCents < 0 || !is_int($quantity) || $quantity < 1) return null;
        $subtotal += $unitCents * $quantity;
        if ($subtotal > 9_999_999_999) return null;
    }
    return $subtotal;
}
