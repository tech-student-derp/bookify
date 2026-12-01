<?php
/** Pure validation and transition helpers for Phase 2.6 Batch A (delivery zone rulesets & staff capabilities). */
declare(strict_types=1);

const BOOKIFY_DELIVERY_ZONES = ['nearby', 'same_region', 'other_regions', 'inter_island_distant'];
const BOOKIFY_STAFF_CAPABILITIES = ['delivery_driver', 'cash_handler', 'delivery_dispatcher'];

function deliveryAdminParseFee(mixed $raw): ?string {
    if (is_int($raw)) {
        $raw = (string) $raw;
    } elseif (is_float($raw)) {
        $raw = number_format($raw, 2, '.', '');
    } elseif (!is_string($raw)) {
        return null;
    }
    $trimmed = trim($raw);
    if (preg_match('/^(0|[1-9][0-9]{0,7})(?:\.([0-9]{1,2}))?$/D', $trimmed, $m) !== 1) {
        return null;
    }
    $cents = ((int) $m[1] * 100) + (int) str_pad($m[2] ?? '', 2, '0');
    if ($cents <= 0 || $cents > 9999999999) {
        return null;
    }
    return intdiv($cents, 100) . '.' . str_pad((string) ($cents % 100), 2, '0', STR_PAD_LEFT);
}

function deliveryAdminValidateVersionCode(mixed $raw): ?string {
    if (!is_string($raw)) return null;
    $trimmed = trim($raw);
    if (preg_match('/^[A-Za-z0-9._-]{1,40}$/D', $trimmed) !== 1) return null;
    return $trimmed;
}

function deliveryAdminValidateRequestKey(mixed $raw): ?string {
    if (!is_string($raw)) return null;
    $trimmed = trim($raw);
    if (preg_match('/^[A-Za-z0-9:_-]{8,80}$/D', $trimmed) !== 1) return null;
    return $trimmed;
}

function deliveryAdminValidateRulesetTransition(
    string $currentStatus,
    bool $isReviewed,
    int $rateCount,
    string $targetAction
): array {
    return match ($targetAction) {
        'reviewed' => $currentStatus !== 'draft'
            ? ['allowed' => false, 'reason' => 'Only draft rulesets can be marked reviewed.']
            : ['allowed' => true, 'reason' => null],
        'approved' => $currentStatus !== 'draft'
            ? ['allowed' => false, 'reason' => 'Only draft rulesets can be approved.']
            : (!$isReviewed
                ? ['allowed' => false, 'reason' => 'Review the draft ruleset before approving it.']
                : ($rateCount !== 4
                    ? ['allowed' => false, 'reason' => 'All four delivery zone rates must be configured before approval.']
                    : ['allowed' => true, 'reason' => null])),
        'active' => $currentStatus !== 'approved'
            ? ['allowed' => false, 'reason' => 'Only approved rulesets can be activated.']
            : ($rateCount !== 4
                ? ['allowed' => false, 'reason' => 'All four delivery zone rates must be present before activation.']
                : ['allowed' => true, 'reason' => null]),
        'retired' => !in_array($currentStatus, ['approved', 'active'], true)
            ? ['allowed' => false, 'reason' => 'Only approved or active rulesets can be retired.']
            : ['allowed' => true, 'reason' => null],
        default => ['allowed' => false, 'reason' => 'Unsupported ruleset transition action.'],
    };
}

function deliveryAdminCompareReplayPayload(array $existingEvent, array $expected): bool {
    foreach ($expected as $key => $value) {
        if ((string) ($existingEvent[$key] ?? '') !== (string) $value) {
            return false;
        }
    }
    return true;
}

function deliveryAdminClassifyDuplicateKey(PDOException $e): string {
    $driverCode = (int) ($e->errorInfo[1] ?? 0);
    if ($driverCode !== 1062 && $e->getCode() !== '23000') {
        return 'other';
    }
    $msg = $e->getMessage();
    if (str_contains($msg, 'uq_dzrse_request') || str_contains($msg, 'uq_dsce_request')) {
        return 'request_key';
    }
    if (str_contains($msg, 'uq_dzrs_version')) {
        return 'version_code';
    }
    if (str_contains($msg, 'PRIMARY')) {
        return 'pair_override';
    }
    return 'other';
}
