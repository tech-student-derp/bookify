<?php
declare(strict_types=1);

require_once __DIR__ . '/../../backend/utils/validation.php';
require_once __DIR__ . '/../../backend/utils/checkout_rules.php';

function expectCheckout(bool $condition, string $label): void {
    if (!$condition) {
        fwrite(STDERR, "FAIL: {$label}\n");
        exit(1);
    }
    fwrite(STDOUT, "PASS: {$label}\n");
}

expectCheckout(checkoutMoneyToCents('125.50') === 12550, 'decimal prices convert to integer cents');
expectCheckout(checkoutMoneyToCents('0') === 0, 'zero delivery fee converts to cents');
expectCheckout(checkoutMoneyToCents('1.999') === null, 'prices with more than two decimal places are rejected');
expectCheckout(checkoutCentsToMoney(12550) === '125.50', 'integer cents format as database money');
expectCheckout(checkoutDeliveryFeeCents(true) === 10000, 'physical orders use the documented PHP 100 fee');
expectCheckout(checkoutDeliveryFeeCents(false) === 0, 'orders without physical items have no delivery fee');

$validAddress = normalizeCheckoutAddress([
    'recipient_name' => '  Ana Reader  ', 'recipient_phone' => '09171234567',
    'address_line' => '12 Sampaguita St.', 'barangay' => 'Barangay 1',
    'city' => 'Quezon City', 'province' => 'Metro Manila', 'region' => 'NCR', 'postal_code' => '',
]);
expectCheckout($validAddress['errors'] === [], 'valid delivery details are accepted');
expectCheckout($validAddress['value']['recipient_name'] === 'Ana Reader', 'delivery details are normalized');
expectCheckout($validAddress['value']['postal_code'] === null, 'empty postal codes remain optional');

$invalidAddress = normalizeCheckoutAddress(['recipient_phone' => '1234']);
expectCheckout(isset($invalidAddress['errors']['address_line']), 'required address fields are validated');
expectCheckout(isset($invalidAddress['errors']['recipient_phone']), 'recipient mobile number is validated');

expectCheckout(checkoutSubtotalCents([
    ['unit_price_cents' => 2599, 'quantity' => 2],
    ['unit_price_cents' => 1000, 'quantity' => 1],
]) === 6198, 'subtotal uses integer arithmetic for multiple lines');
expectCheckout(checkoutSubtotalCents([['unit_price_cents' => -1, 'quantity' => 1]]) === null, 'invalid order lines are rejected');
expectCheckout(checkoutSubtotalCents([['unit_price_cents' => 9999999999, 'quantity' => 2]]) === null, 'unsupported order totals are rejected');
