<?php
declare(strict_types=1);

require_once __DIR__ . '/../../backend/utils/delivery_admin_rules.php';

function assertTrue(bool $cond, string $label): void {
    if (!$cond) {
        fwrite(STDERR, "FAIL: {$label}\n");
        exit(1);
    }
}

assertTrue(deliveryAdminParseFee('50') === '50.00', 'parseFee integer string');
assertTrue(deliveryAdminParseFee('120.5') === '120.50', 'parseFee 1 decimal');
assertTrue(deliveryAdminParseFee('0.00') === null, 'parseFee rejects zero');
assertTrue(deliveryAdminParseFee('-10.00') === null, 'parseFee rejects negative');
assertTrue(deliveryAdminParseFee('12.345') === null, 'parseFee rejects 3 decimals');

assertTrue(deliveryAdminValidateVersionCode('v2026.12.01-a') === 'v2026.12.01-a', 'valid version code');
assertTrue(deliveryAdminValidateVersionCode('bad code!') === null, 'rejects spaces/bang');
assertTrue(deliveryAdminValidateRequestKey('rs_create:12345678') === 'rs_create:12345678', 'valid request key');
assertTrue(deliveryAdminValidateRequestKey('short') === null, 'rejects short request key');

// Transition gates
assertTrue(deliveryAdminValidateRulesetTransition('draft', false, 4, 'approved')['allowed'] === false, 'unreviewed draft cannot be approved');
assertTrue(deliveryAdminValidateRulesetTransition('draft', true, 3, 'approved')['allowed'] === false, 'incomplete 3/4 rates cannot be approved');
assertTrue(deliveryAdminValidateRulesetTransition('draft', true, 4, 'approved')['allowed'] === true, 'reviewed 4/4 draft can be approved');
assertTrue(deliveryAdminValidateRulesetTransition('approved', true, 4, 'active')['allowed'] === true, 'approved 4/4 can be activated');
assertTrue(deliveryAdminValidateRulesetTransition('active', true, 4, 'retired')['allowed'] === true, 'active can be retired');
assertTrue(deliveryAdminValidateRulesetTransition('retired', true, 4, 'active')['allowed'] === false, 'retired cannot be activated');

// Replay payload comparison
assertTrue(deliveryAdminCompareReplayPayload(['rule_set_id' => 5, 'new_value' => '50.00'], ['rule_set_id' => 5, 'new_value' => '50.00']) === true, 'matching replay');
assertTrue(deliveryAdminCompareReplayPayload(['rule_set_id' => 5, 'new_value' => '50.00'], ['rule_set_id' => 5, 'new_value' => '70.00']) === false, 'conflicting replay');

echo "delivery_admin_rules_test: ALL PASSED\n";
