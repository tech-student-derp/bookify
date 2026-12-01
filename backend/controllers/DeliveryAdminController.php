<?php
/**
 * Admin-only management for Phase 2.5 delivery zone rulesets and staff capabilities.
 *
 * Shared lock order for future dispatch/assignment endpoints:
 *   1. users (WHERE id = ? FOR UPDATE)
 *   2. delivery_staff_capabilities (WHERE user_id = ? AND capability = ? FOR UPDATE)
 *   3. shipment_assignments / shipment_cod_cash_handler_assignments (active_slot = 1)
 */
declare(strict_types=1);

ob_start();
require_once __DIR__ . '/../config/env.php';
require_once __DIR__ . '/../utils/response.php';
require_once __DIR__ . '/../config/session.php';
require_once __DIR__ . '/../config/database.php';
require_once __DIR__ . '/../utils/csrf.php';
require_once __DIR__ . '/../utils/audit.php';
require_once __DIR__ . '/../middleware/auth.php';
require_once __DIR__ . '/../utils/delivery_admin_rules.php';

set_exception_handler(static function (Throwable $e): void {
    error_log('Delivery admin API error: ' . $e->getMessage());
    errorResponse('The requested delivery administration operation failed.', 500);
});

requireAuth();
$db = getDB();
requireDatabaseRole($db, 'admin');
requireDeliveryAdminSchema($db);
requireAuditSchema($db);

$action = is_string($_GET['action'] ?? null) ? $_GET['action'] : '';
$actions = [
    'rulesets', 'ruleset', 'localities',
    'ruleset-create', 'ruleset-set-rate', 'ruleset-add-override', 'ruleset-remove-override', 'ruleset-transition',
    'staff-capabilities', 'staff-capability-history', 'capability-grant', 'capability-revoke',
];
if (!in_array($action, $actions, true)) {
    errorResponse('Unknown delivery administration action.', 404);
}

match ($action) {
    'rulesets' => listRulesets($db),
    'ruleset' => getRuleset($db),
    'localities' => searchLocalities($db),
    'ruleset-create' => createRuleset($db),
    'ruleset-set-rate' => setRulesetRate($db),
    'ruleset-add-override' => addPairOverride($db),
    'ruleset-remove-override' => removePairOverride($db),
    'ruleset-transition' => transitionRuleset($db),
    'staff-capabilities' => listStaffCapabilities($db),
    'staff-capability-history' => getStaffCapabilityHistory($db),
    'capability-grant' => grantStaffCapability($db),
    'capability-revoke' => revokeStaffCapability($db),
};

function requireDeliveryAdminSchema(PDO $db): void {
    $required = [
        'delivery_zone_rule_sets', 'delivery_zone_rule_set_events',
        'delivery_zone_rates', 'delivery_zone_pair_overrides',
        'delivery_staff_capabilities', 'delivery_staff_capability_events',
        'psgc_dataset_versions', 'locality_versions', 'locality_entities',
    ];
    $placeholders = implode(',', array_fill(0, count($required), '?'));
    $stmt = $db->prepare(
        "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ({$placeholders})"
    );
    $stmt->execute($required);
    if ((int) $stmt->fetchColumn() !== count($required)) {
        errorResponse('Apply the Phase 2.5B and 2.5C migrations before managing delivery rules and capabilities.', 503);
    }
}

function adminActor(PDO $db): int {
    requireDatabaseRole($db, 'admin');
    return (int) $_SESSION['user_id'];
}

function adminPostBody(): array {
    requireMethod('POST');
    if (!validateCsrfToken()) {
        errorResponse('Invalid or missing CSRF token.', 403);
    }
    return getJsonBody();
}

function daPositiveId(mixed $value, string $field): int {
    $id = filter_var($value, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
    if ($id === false) {
        errorResponse("A valid {$field} is required.", 422);
    }
    return (int) $id;
}

function daReason(mixed $value, int $max = 1000): string {
    if (!is_string($value)) {
        errorResponse('A valid reason is required.', 422);
    }
    $text = trim(strip_tags($value));
    if ($text === '' || mb_strlen($text) > $max) {
        errorResponse('Enter a reason between 1 and 1000 characters.', 422);
    }
    return $text;
}

function daRequestKey(array $body): string {
    $key = deliveryAdminValidateRequestKey($body['request_key'] ?? null);
    if ($key === null) {
        errorResponse('A valid request_key (8-80 alphanumeric, colon, underscore, or hyphen characters) is required.', 422);
    }
    return $key;
}

function checkRulesetEventReplay(PDO $db, string $requestKey, array $expected): ?array {
    $stmt = $db->prepare(
        'SELECT id, rule_set_id, event_type, change_key, previous_value, new_value, admin_user_id
         FROM delivery_zone_rule_set_events WHERE request_key = ? FOR UPDATE'
    );
    $stmt->execute([$requestKey]);
    $row = $stmt->fetch(PDO::FETCH_ASSOC);
    if (!$row) {
        return null;
    }
    if (!deliveryAdminCompareReplayPayload($row, $expected)) {
        $db->rollBack();
        errorResponse('Request key was already used for a different ruleset operation.', 409);
    }
    return $row;
}

function checkCapabilityEventReplay(PDO $db, string $requestKey, array $expected): ?array {
    $stmt = $db->prepare(
        'SELECT id, user_id, capability, event_type, previous_status, new_status, admin_user_id
         FROM delivery_staff_capability_events WHERE request_key = ? FOR UPDATE'
    );
    $stmt->execute([$requestKey]);
    $row = $stmt->fetch(PDO::FETCH_ASSOC);
    if (!$row) {
        return null;
    }
    if (!deliveryAdminCompareReplayPayload($row, $expected)) {
        $db->rollBack();
        errorResponse('Request key was already used for a different capability operation.', 409);
    }
    return $row;
}

function listRulesets(PDO $db): never {
    requireMethod('GET');
    $rulesets = $db->query(
        'SELECT r.id, r.version_code, r.psgc_dataset_version_id, r.status, r.active_slot,
                r.created_at, r.reviewed_at, r.approved_at, r.activated_at, r.retired_at,
                p.edition_code AS psgc_edition_code, p.status AS psgc_status,
                (SELECT COUNT(*) FROM delivery_zone_rates z WHERE z.rule_set_id = r.id) AS rate_count,
                (SELECT COUNT(*) FROM delivery_zone_pair_overrides o WHERE o.rule_set_id = r.id) AS override_count
         FROM delivery_zone_rule_sets r
         INNER JOIN psgc_dataset_versions p ON p.id = r.psgc_dataset_version_id
         ORDER BY (r.active_slot = 1) DESC, r.created_at DESC, r.id DESC'
    )->fetchAll(PDO::FETCH_ASSOC);

    $datasets = $db->query(
        "SELECT id, edition_code, release_name, status FROM psgc_dataset_versions WHERE status IN ('approved','active') ORDER BY (status = 'active') DESC, id DESC"
    )->fetchAll(PDO::FETCH_ASSOC);

    successResponse(['rulesets' => $rulesets, 'psgc_datasets' => $datasets]);
}

function getRuleset(PDO $db): never {
    requireMethod('GET');
    $id = daPositiveId($_GET['id'] ?? null, 'ruleset id');
    $stmt = $db->prepare(
        'SELECT r.*, p.edition_code AS psgc_edition_code, p.status AS psgc_status
         FROM delivery_zone_rule_sets r
         INNER JOIN psgc_dataset_versions p ON p.id = r.psgc_dataset_version_id
         WHERE r.id = ? LIMIT 1'
    );
    $stmt->execute([$id]);
    $ruleset = $stmt->fetch(PDO::FETCH_ASSOC);
    if (!$ruleset) {
        errorResponse('Delivery zone ruleset not found.', 404);
    }

    $rates = $db->prepare('SELECT zone_code, fee, created_at FROM delivery_zone_rates WHERE rule_set_id = ? ORDER BY FIELD(zone_code, \'nearby\',\'same_region\',\'other_regions\',\'inter_island_distant\')');
    $rates->execute([$id]);

    $overrides = $db->prepare(
        "SELECT o.origin_locality_entity_id, o.destination_locality_entity_id, o.zone_code, o.rationale, o.reviewed_at,
                orig.name AS origin_name, orig.psgc_code AS origin_code,
                dest.name AS destination_name, dest.psgc_code AS destination_code
         FROM delivery_zone_pair_overrides o
         INNER JOIN locality_versions orig ON orig.dataset_version_id = o.psgc_dataset_version_id AND orig.entity_id = o.origin_locality_entity_id
         INNER JOIN locality_versions dest ON dest.dataset_version_id = o.psgc_dataset_version_id AND dest.entity_id = o.destination_locality_entity_id
         WHERE o.rule_set_id = ? ORDER BY orig.name, dest.name"
    );
    $overrides->execute([$id]);

    $events = $db->prepare(
        "SELECT e.id, e.event_type, e.change_key, e.previous_value, e.new_value, e.reason, e.request_key, e.occurred_at,
                CONCAT(u.first_name, ' ', u.last_name) AS admin_name
         FROM delivery_zone_rule_set_events e
         INNER JOIN users u ON u.id = e.admin_user_id
         WHERE e.rule_set_id = ? ORDER BY e.occurred_at DESC, e.id DESC"
    );
    $events->execute([$id]);

    successResponse([
        'ruleset' => $ruleset,
        'rates' => $rates->fetchAll(PDO::FETCH_ASSOC),
        'overrides' => $overrides->fetchAll(PDO::FETCH_ASSOC),
        'events' => $events->fetchAll(PDO::FETCH_ASSOC),
    ]);
}

function searchLocalities(PDO $db): never {
    requireMethod('GET');
    $datasetId = daPositiveId($_GET['psgc_dataset_version_id'] ?? null, 'psgc dataset version id');
    $q = is_string($_GET['q'] ?? null) ? trim($_GET['q']) : '';
    if (mb_strlen($q) > 80) {
        errorResponse('Search query is too long.', 422);
    }
    $params = [$datasetId];
    $where = '';
    if ($q !== '') {
        $where = ' AND (v.name LIKE ? OR v.psgc_code LIKE ?)';
        $params[] = '%' . $q . '%';
        $params[] = '%' . $q . '%';
    }
    $stmt = $db->prepare(
        "SELECT v.entity_id, v.psgc_code, v.name
         FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
         WHERE v.dataset_version_id = ? AND v.geographic_level = 'city_municipality' AND v.mapping_status = 'reviewed'{$where}
         ORDER BY v.name ASC LIMIT 50"
    );
    $stmt->execute($params);
    successResponse(['localities' => $stmt->fetchAll(PDO::FETCH_ASSOC)]);
}

function createRuleset(PDO $db): never {
    $adminId = adminActor($db);
    $body = adminPostBody();
    $versionCode = deliveryAdminValidateVersionCode($body['version_code'] ?? null);
    if ($versionCode === null) {
        errorResponse('Enter a valid version_code (1-40 alphanumeric, dot, underscore, or hyphen characters).', 422);
    }
    $psgcId = daPositiveId($body['psgc_dataset_version_id'] ?? null, 'PSGC dataset version id');
    $reason = daReason($body['reason'] ?? null);
    $requestKey = daRequestKey($body);

    $db->beginTransaction();
    try {
        $replay = checkRulesetEventReplay($db, $requestKey, [
            'event_type' => 'created',
            'change_key' => 'ruleset',
            'new_value' => $versionCode,
            'admin_user_id' => $adminId,
        ]);
        if ($replay !== null) {
            $db->rollBack();
            successResponse(['message' => 'Ruleset already created.', 'ruleset_id' => (int) $replay['rule_set_id'], 'idempotent_replay' => true]);
        }

        $psgcStmt = $db->prepare("SELECT id, status FROM psgc_dataset_versions WHERE id = ? FOR UPDATE");
        $psgcStmt->execute([$psgcId]);
        $psgc = $psgcStmt->fetch(PDO::FETCH_ASSOC);
        if (!$psgc || !in_array($psgc['status'], ['approved', 'active'], true)) {
            $db->rollBack();
            errorResponse('Choose an approved or active PSGC dataset version.', 422);
        }

        $ins = $db->prepare(
            "INSERT INTO delivery_zone_rule_sets (version_code, psgc_dataset_version_id, status, active_slot, created_by)
             VALUES (?, ?, 'draft', NULL, ?)"
        );
        $ins->execute([$versionCode, $psgcId, $adminId]);
        $ruleSetId = (int) $db->lastInsertId();

        $ev = $db->prepare(
            "INSERT INTO delivery_zone_rule_set_events
             (rule_set_id, event_type, change_key, previous_value, new_value, admin_user_id, reason, request_key, occurred_at)
             VALUES (?, 'created', 'ruleset', NULL, ?, ?, ?, ?, NOW())"
        );
        $ev->execute([$ruleSetId, $versionCode, $adminId, $reason, $requestKey]);

        recordAdminAudit($db, $adminId, 'delivery_ruleset.create', 'delivery_zone_rule_set', $ruleSetId, ['version_code' => $versionCode, 'psgc_dataset_version_id' => $psgcId, 'reason' => $reason]);
        $db->commit();
        successResponse(['message' => 'Draft ruleset created.', 'ruleset_id' => $ruleSetId], 201);
    } catch (PDOException $e) {
        if ($db->inTransaction()) $db->rollBack();
        $kind = deliveryAdminClassifyDuplicateKey($e);
        if ($kind === 'version_code') {
            errorResponse('A ruleset with this version code already exists.', 409);
        }
        if ($kind === 'request_key') {
            errorResponse('Request key conflict on ruleset creation.', 409);
        }
        throw $e;
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }
}

function setRulesetRate(PDO $db): never {
    $adminId = adminActor($db);
    $body = adminPostBody();
    $ruleSetId = daPositiveId($body['rule_set_id'] ?? null, 'ruleset id');
    $zoneCode = is_string($body['zone_code'] ?? null) ? $body['zone_code'] : '';
    if (!in_array($zoneCode, BOOKIFY_DELIVERY_ZONES, true)) {
        errorResponse('Choose a valid delivery zone.', 422);
    }
    $fee = deliveryAdminParseFee($body['fee'] ?? null);
    if ($fee === null) {
        errorResponse('Enter a positive delivery fee up to 2 decimal places.', 422);
    }
    $reason = daReason($body['reason'] ?? null);
    $requestKey = daRequestKey($body);

    $db->beginTransaction();
    try {
        $replay = checkRulesetEventReplay($db, $requestKey, [
            'rule_set_id' => $ruleSetId,
            'event_type' => 'value_changed',
            'change_key' => 'rate:' . $zoneCode,
            'new_value' => $fee,
            'admin_user_id' => $adminId,
        ]);
        if ($replay !== null) {
            $db->rollBack();
            successResponse(['message' => 'Zone rate already recorded.', 'idempotent_replay' => true]);
        }

        $rsStmt = $db->prepare('SELECT id, status, reviewed_by, reviewed_at FROM delivery_zone_rule_sets WHERE id = ? FOR UPDATE');
        $rsStmt->execute([$ruleSetId]);
        $rs = $rsStmt->fetch(PDO::FETCH_ASSOC);
        if (!$rs) { $db->rollBack(); errorResponse('Delivery zone ruleset not found.', 404); }
        if ($rs['status'] !== 'draft') { $db->rollBack(); errorResponse('Only draft rulesets can have their rates edited.', 409); }

        $prevStmt = $db->prepare('SELECT fee FROM delivery_zone_rates WHERE rule_set_id = ? AND zone_code = ? FOR UPDATE');
        $prevStmt->execute([$ruleSetId, $zoneCode]);
        $prevFee = $prevStmt->fetchColumn();

        $upsert = $db->prepare(
            'INSERT INTO delivery_zone_rates (rule_set_id, zone_code, fee, created_at)
             VALUES (?, ?, ?, NOW())
             ON DUPLICATE KEY UPDATE fee = VALUES(fee)'
        );
        $upsert->execute([$ruleSetId, $zoneCode, $fee]);

        $reviewInvalidated = $rs['reviewed_by'] !== null || $rs['reviewed_at'] !== null;
        if ($reviewInvalidated) {
            $db->prepare('UPDATE delivery_zone_rule_sets SET reviewed_by = NULL, reviewed_at = NULL WHERE id = ?')->execute([$ruleSetId]);
        }

        $db->prepare(
            "INSERT INTO delivery_zone_rule_set_events
             (rule_set_id, event_type, change_key, previous_value, new_value, admin_user_id, reason, request_key, occurred_at)
             VALUES (?, 'value_changed', ?, ?, ?, ?, ?, ?, NOW())"
        )->execute([$ruleSetId, 'rate:' . $zoneCode, $prevFee === false ? null : (string) $prevFee, $fee, $adminId, $reason, $requestKey]);

        recordAdminAudit($db, $adminId, 'delivery_ruleset.rate_change', 'delivery_zone_rule_set', $ruleSetId, [
            'zone_code' => $zoneCode, 'previous_fee' => $prevFee === false ? null : (string) $prevFee,
            'new_fee' => $fee, 'review_invalidated' => $reviewInvalidated, 'reason' => $reason,
        ]);
        $db->commit();
        successResponse(['message' => 'Zone rate saved.', 'review_invalidated' => $reviewInvalidated]);
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }
}

function addPairOverride(PDO $db): never {
    $adminId = adminActor($db);
    $body = adminPostBody();
    $ruleSetId = daPositiveId($body['rule_set_id'] ?? null, 'ruleset id');
    $originId = daPositiveId($body['origin_locality_entity_id'] ?? null, 'origin locality');
    $destId = daPositiveId($body['destination_locality_entity_id'] ?? null, 'destination locality');
    if ($originId === $destId) {
        errorResponse('Origin and destination localities must be different.', 422);
    }
    $rationale = daReason($body['rationale'] ?? null);
    $requestKey = daRequestKey($body);
    $changeKey = "override:{$originId}->{$destId}";

    $db->beginTransaction();
    try {
        $replay = checkRulesetEventReplay($db, $requestKey, [
            'rule_set_id' => $ruleSetId,
            'event_type' => 'value_changed',
            'change_key' => $changeKey,
            'new_value' => 'inter_island_distant',
            'admin_user_id' => $adminId,
        ]);
        if ($replay !== null) {
            $db->rollBack();
            successResponse(['message' => 'Pair override already recorded.', 'idempotent_replay' => true]);
        }

        $rsStmt = $db->prepare('SELECT id, psgc_dataset_version_id, status, reviewed_by, reviewed_at FROM delivery_zone_rule_sets WHERE id = ? FOR UPDATE');
        $rsStmt->execute([$ruleSetId]);
        $rs = $rsStmt->fetch(PDO::FETCH_ASSOC);
        if (!$rs) { $db->rollBack(); errorResponse('Delivery zone ruleset not found.', 404); }
        if ($rs['status'] !== 'draft') { $db->rollBack(); errorResponse('Only draft rulesets can edit pair overrides.', 409); }

        $locCheck = $db->prepare(
            "SELECT COUNT(*) FROM locality_versions v
             INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
             WHERE v.dataset_version_id = ? AND v.entity_id IN (?, ?)
               AND v.geographic_level = 'city_municipality' AND v.mapping_status = 'reviewed'"
        );
        $locCheck->execute([(int) $rs['psgc_dataset_version_id'], $originId, $destId]);
        if ((int) $locCheck->fetchColumn() !== 2) {
            $db->rollBack();
            errorResponse('Both origin and destination must be active, reviewed cities/municipalities in this ruleset PSGC dataset.', 422);
        }

        $db->prepare(
            "INSERT INTO delivery_zone_pair_overrides
             (rule_set_id, psgc_dataset_version_id, origin_locality_entity_id, destination_locality_entity_id, zone_code, rationale, reviewed_by, reviewed_at)
             VALUES (?, ?, ?, ?, 'inter_island_distant', ?, ?, NOW())"
        )->execute([$ruleSetId, (int) $rs['psgc_dataset_version_id'], $originId, $destId, $rationale, $adminId]);

        $reviewInvalidated = $rs['reviewed_by'] !== null || $rs['reviewed_at'] !== null;
        if ($reviewInvalidated) {
            $db->prepare('UPDATE delivery_zone_rule_sets SET reviewed_by = NULL, reviewed_at = NULL WHERE id = ?')->execute([$ruleSetId]);
        }

        $db->prepare(
            "INSERT INTO delivery_zone_rule_set_events
             (rule_set_id, event_type, change_key, previous_value, new_value, admin_user_id, reason, request_key, occurred_at)
             VALUES (?, 'value_changed', ?, NULL, 'inter_island_distant', ?, ?, ?, NOW())"
        )->execute([$ruleSetId, $changeKey, $adminId, $rationale, $requestKey]);

        recordAdminAudit($db, $adminId, 'delivery_ruleset.override_add', 'delivery_zone_rule_set', $ruleSetId, [
            'origin_locality_entity_id' => $originId, 'destination_locality_entity_id' => $destId,
            'review_invalidated' => $reviewInvalidated, 'rationale' => $rationale,
        ]);
        $db->commit();
        successResponse(['message' => 'Pair override added.', 'review_invalidated' => $reviewInvalidated], 201);
    } catch (PDOException $e) {
        if ($db->inTransaction()) $db->rollBack();
        if (deliveryAdminClassifyDuplicateKey($e) === 'pair_override') {
            errorResponse('This directional locality-pair override already exists in the ruleset.', 409);
        }
        throw $e;
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }
}

function removePairOverride(PDO $db): never {
    $adminId = adminActor($db);
    $body = adminPostBody();
    $ruleSetId = daPositiveId($body['rule_set_id'] ?? null, 'ruleset id');
    $originId = daPositiveId($body['origin_locality_entity_id'] ?? null, 'origin locality');
    $destId = daPositiveId($body['destination_locality_entity_id'] ?? null, 'destination locality');
    $reason = daReason($body['reason'] ?? null);
    $requestKey = daRequestKey($body);
    $changeKey = "override:{$originId}->{$destId}";

    $db->beginTransaction();
    try {
        $replay = checkRulesetEventReplay($db, $requestKey, [
            'rule_set_id' => $ruleSetId,
            'event_type' => 'value_changed',
            'change_key' => $changeKey,
            'new_value' => 'removed',
            'admin_user_id' => $adminId,
        ]);
        if ($replay !== null) {
            $db->rollBack();
            successResponse(['message' => 'Pair override already removed.', 'idempotent_replay' => true]);
        }

        $rsStmt = $db->prepare('SELECT id, status, reviewed_by, reviewed_at FROM delivery_zone_rule_sets WHERE id = ? FOR UPDATE');
        $rsStmt->execute([$ruleSetId]);
        $rs = $rsStmt->fetch(PDO::FETCH_ASSOC);
        if (!$rs) { $db->rollBack(); errorResponse('Delivery zone ruleset not found.', 404); }
        if ($rs['status'] !== 'draft') { $db->rollBack(); errorResponse('Only draft rulesets can edit pair overrides.', 409); }

        $del = $db->prepare('DELETE FROM delivery_zone_pair_overrides WHERE rule_set_id = ? AND origin_locality_entity_id = ? AND destination_locality_entity_id = ?');
        $del->execute([$ruleSetId, $originId, $destId]);
        if ($del->rowCount() !== 1) {
            $db->rollBack();
            errorResponse('Pair override not found.', 404);
        }

        $reviewInvalidated = $rs['reviewed_by'] !== null || $rs['reviewed_at'] !== null;
        if ($reviewInvalidated) {
            $db->prepare('UPDATE delivery_zone_rule_sets SET reviewed_by = NULL, reviewed_at = NULL WHERE id = ?')->execute([$ruleSetId]);
        }

        $db->prepare(
            "INSERT INTO delivery_zone_rule_set_events
             (rule_set_id, event_type, change_key, previous_value, new_value, admin_user_id, reason, request_key, occurred_at)
             VALUES (?, 'value_changed', ?, 'inter_island_distant', 'removed', ?, ?, ?, NOW())"
        )->execute([$ruleSetId, $changeKey, $adminId, $reason, $requestKey]);

        recordAdminAudit($db, $adminId, 'delivery_ruleset.override_remove', 'delivery_zone_rule_set', $ruleSetId, [
            'origin_locality_entity_id' => $originId, 'destination_locality_entity_id' => $destId,
            'review_invalidated' => $reviewInvalidated, 'reason' => $reason,
        ]);
        $db->commit();
        successResponse(['message' => 'Pair override removed.', 'review_invalidated' => $reviewInvalidated]);
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }
}

function transitionRuleset(PDO $db): never {
    $adminId = adminActor($db);
    $body = adminPostBody();
    $ruleSetId = daPositiveId($body['rule_set_id'] ?? null, 'ruleset id');
    $target = is_string($body['target_status'] ?? null) ? $body['target_status'] : '';
    $reason = daReason($body['reason'] ?? null);
    $requestKey = daRequestKey($body);

    $db->beginTransaction();
    try {
        $replay = checkRulesetEventReplay($db, $requestKey, [
            'rule_set_id' => $ruleSetId,
            'event_type' => $target,
            'change_key' => 'status',
            'new_value' => $target,
            'admin_user_id' => $adminId,
        ]);
        if ($replay !== null) {
            $db->rollBack();
            successResponse(['message' => "Ruleset transition ({$target}) already applied.", 'idempotent_replay' => true]);
        }

        $activePsgcId = null;
        $activeRsId = null;
        if ($target === 'active') {
            // Deterministic lock order: active psgc_dataset_versions first, then rulesets in ascending id order.
            $psgcStmt = $db->query("SELECT id FROM psgc_dataset_versions WHERE status = 'active' LIMIT 1 FOR UPDATE");
            $activePsgcId = $psgcStmt->fetchColumn();
            if ($activePsgcId === false) {
                $db->rollBack();
                errorResponse('An active PSGC dataset version is required before activating a ruleset.', 409);
            }
            $activePsgcId = (int) $activePsgcId;
            $curActive = $db->query('SELECT id FROM delivery_zone_rule_sets WHERE active_slot = 1 LIMIT 1')->fetchColumn();
            $activeRsId = $curActive === false ? null : (int) $curActive;
        }

        if ($activeRsId !== null && $activeRsId !== $ruleSetId) {
            $ids = [$ruleSetId, $activeRsId];
            sort($ids, SORT_NUMERIC);
            $lockStmt = $db->prepare('SELECT id, psgc_dataset_version_id, status, active_slot, reviewed_by, reviewed_at FROM delivery_zone_rule_sets WHERE id IN (?, ?) ORDER BY id ASC FOR UPDATE');
            $lockStmt->execute($ids);
            $rows = [];
            foreach ($lockStmt->fetchAll(PDO::FETCH_ASSOC) as $r) {
                $rows[(int) $r['id']] = $r;
            }
            $rs = $rows[$ruleSetId] ?? null;
            $priorActive = $rows[$activeRsId] ?? null;
        } else {
            $rsStmt = $db->prepare('SELECT id, psgc_dataset_version_id, status, active_slot, reviewed_by, reviewed_at FROM delivery_zone_rule_sets WHERE id = ? FOR UPDATE');
            $rsStmt->execute([$ruleSetId]);
            $rs = $rsStmt->fetch(PDO::FETCH_ASSOC) ?: null;
            $priorActive = null;
        }

        if (!$rs) {
            $db->rollBack();
            errorResponse('Delivery zone ruleset not found.', 404);
        }

        $rateCountStmt = $db->prepare('SELECT COUNT(*) FROM delivery_zone_rates WHERE rule_set_id = ? FOR UPDATE');
        $rateCountStmt->execute([$ruleSetId]);
        $rateCount = (int) $rateCountStmt->fetchColumn();

        $isReviewed = $rs['reviewed_by'] !== null && $rs['reviewed_at'] !== null;
        $check = deliveryAdminValidateRulesetTransition((string) $rs['status'], $isReviewed, $rateCount, $target);
        if (!$check['allowed']) {
            $db->rollBack();
            errorResponse((string) $check['reason'], 409);
        }

        if ($target === 'active' && (int) $rs['psgc_dataset_version_id'] !== $activePsgcId) {
            $db->rollBack();
            errorResponse('Ruleset PSGC dataset version does not match the currently active PSGC dataset.', 409);
        }

        $prevStatus = (string) $rs['status'];
        if ($target === 'reviewed') {
            $db->prepare('UPDATE delivery_zone_rule_sets SET reviewed_by = ?, reviewed_at = NOW() WHERE id = ?')->execute([$adminId, $ruleSetId]);
        } elseif ($target === 'approved') {
            $db->prepare("UPDATE delivery_zone_rule_sets SET status = 'approved', approved_by = ?, approved_at = NOW() WHERE id = ? AND status = 'draft'")->execute([$adminId, $ruleSetId]);
        } elseif ($target === 'active') {
            if ($priorActive && (int) $priorActive['active_slot'] === 1) {
                $priorId = (int) $priorActive['id'];
                $db->prepare("UPDATE delivery_zone_rule_sets SET status = 'retired', active_slot = NULL, retired_by = ?, retired_at = NOW() WHERE id = ? AND active_slot = 1")->execute([$adminId, $priorId]);
                $db->prepare(
                    "INSERT INTO delivery_zone_rule_set_events
                     (rule_set_id, event_type, change_key, previous_value, new_value, admin_user_id, reason, request_key, occurred_at)
                     VALUES (?, 'retired', 'status', 'active', 'retired', ?, ?, ?, NOW())"
                )->execute([$priorId, $adminId, 'Superseded by ruleset #' . $ruleSetId . ': ' . $reason, $requestKey . ':retire']);
            }
            $db->prepare("UPDATE delivery_zone_rule_sets SET status = 'active', active_slot = 1, activated_by = ?, activated_at = NOW() WHERE id = ? AND status = 'approved'")->execute([$adminId, $ruleSetId]);
        } elseif ($target === 'retired') {
            $db->prepare("UPDATE delivery_zone_rule_sets SET status = 'retired', active_slot = NULL, retired_by = ?, retired_at = NOW() WHERE id = ?")->execute([$adminId, $ruleSetId]);
        }

        $db->prepare(
            "INSERT INTO delivery_zone_rule_set_events
             (rule_set_id, event_type, change_key, previous_value, new_value, admin_user_id, reason, request_key, occurred_at)
             VALUES (?, ?, 'status', ?, ?, ?, ?, ?, NOW())"
        )->execute([$ruleSetId, $target, $prevStatus, $target === 'reviewed' ? 'reviewed' : $target, $adminId, $reason, $requestKey]);

        recordAdminAudit($db, $adminId, 'delivery_ruleset.' . $target, 'delivery_zone_rule_set', $ruleSetId, ['from_status' => $prevStatus, 'to_status' => $target, 'reason' => $reason]);
        $db->commit();
        successResponse(['message' => 'Ruleset updated: ' . $target . '.']);
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }
}

function listStaffCapabilities(PDO $db): never {
    requireMethod('GET');
    $staff = $db->query(
        "SELECT id, first_name, last_name, email, account_status, is_verified
         FROM users WHERE role = 'staff' ORDER BY first_name, last_name, id"
    )->fetchAll(PDO::FETCH_ASSOC);

    $caps = $db->query(
        "SELECT c.user_id, c.capability, c.status, c.granted_at, c.grant_reason, c.revoked_at, c.revoke_reason,
                CONCAT(g.first_name, ' ', g.last_name) AS granted_by_name,
                CONCAT(r.first_name, ' ', r.last_name) AS revoked_by_name
         FROM delivery_staff_capabilities c
         INNER JOIN users g ON g.id = c.granted_by
         LEFT JOIN users r ON r.id = c.revoked_by"
    )->fetchAll(PDO::FETCH_ASSOC);

    $grouped = [];
    foreach ($caps as $c) {
        $grouped[(int) $c['user_id']][$c['capability']] = $c;
    }
    foreach ($staff as &$person) {
        $person['capabilities'] = $grouped[(int) $person['id']] ?? new stdClass();
    }
    unset($person);

    successResponse(['staff' => $staff]);
}

function getStaffCapabilityHistory(PDO $db): never {
    requireMethod('GET');
    $userId = daPositiveId($_GET['user_id'] ?? null, 'staff user id');
    $stmt = $db->prepare(
        "SELECT e.id, e.user_id, e.capability, e.event_type, e.previous_status, e.new_status,
                e.reason, e.request_key, e.occurred_at,
                CONCAT(a.first_name, ' ', a.last_name) AS admin_name
         FROM delivery_staff_capability_events e
         INNER JOIN users a ON a.id = e.admin_user_id
         WHERE e.user_id = ? ORDER BY e.occurred_at DESC, e.id DESC"
    );
    $stmt->execute([$userId]);
    successResponse(['events' => $stmt->fetchAll(PDO::FETCH_ASSOC)]);
}

function grantStaffCapability(PDO $db): never {
    $adminId = adminActor($db);
    $body = adminPostBody();
    $userId = daPositiveId($body['user_id'] ?? null, 'staff user id');
    $capability = is_string($body['capability'] ?? null) ? $body['capability'] : '';
    if (!in_array($capability, BOOKIFY_STAFF_CAPABILITIES, true)) {
        errorResponse('Choose a valid delivery capability.', 422);
    }
    $reason = daReason($body['reason'] ?? null);
    $requestKey = daRequestKey($body);

    $db->beginTransaction();
    try {
        // Check idempotent replay before mutating
        $stmtReplay = $db->prepare(
            'SELECT id, user_id, capability, event_type, new_status, admin_user_id
             FROM delivery_staff_capability_events WHERE request_key = ? FOR UPDATE'
        );
        $stmtReplay->execute([$requestKey]);
        $existingEv = $stmtReplay->fetch(PDO::FETCH_ASSOC);
        if ($existingEv) {
            $same = (int) $existingEv['user_id'] === $userId
                && (string) $existingEv['capability'] === $capability
                && in_array((string) $existingEv['event_type'], ['granted', 'reactivated'], true)
                && (string) $existingEv['new_status'] === 'active'
                && (int) $existingEv['admin_user_id'] === $adminId;
            $db->rollBack();
            if ($same) {
                successResponse(['message' => 'Capability grant already recorded.', 'idempotent_replay' => true]);
            }
            errorResponse('Request key was already used for a different capability operation.', 409);
        }

        // Lock order: users -> delivery_staff_capabilities
        $userStmt = $db->prepare('SELECT id, role, account_status FROM users WHERE id = ? FOR UPDATE');
        $userStmt->execute([$userId]);
        $user = $userStmt->fetch(PDO::FETCH_ASSOC);
        if (!$user || $user['role'] !== 'staff' || $user['account_status'] !== 'active') {
            $db->rollBack();
            errorResponse('Capabilities can only be granted to active staff accounts.', 422);
        }

        $capStmt = $db->prepare('SELECT status FROM delivery_staff_capabilities WHERE user_id = ? AND capability = ? FOR UPDATE');
        $capStmt->execute([$userId, $capability]);
        $curStatus = $capStmt->fetchColumn();

        if ($curStatus === 'active') {
            $db->rollBack();
            errorResponse('This staff account already holds an active ' . $capability . ' capability.', 409);
        }

        if ($curStatus === false) {
            $eventType = 'granted';
            $prevStatus = null;
            $db->prepare(
                "INSERT INTO delivery_staff_capabilities
                 (user_id, capability, status, granted_by, granted_at, grant_reason)
                 VALUES (?, ?, 'active', ?, NOW(), ?)"
            )->execute([$userId, $capability, $adminId, $reason]);
        } else {
            $eventType = 'reactivated';
            $prevStatus = 'inactive';
            $db->prepare(
                "UPDATE delivery_staff_capabilities
                 SET status = 'active', granted_by = ?, granted_at = NOW(), grant_reason = ?,
                     revoked_by = NULL, revoked_at = NULL, revoke_reason = NULL
                 WHERE user_id = ? AND capability = ?"
            )->execute([$adminId, $reason, $userId, $capability]);
        }

        $db->prepare(
            "INSERT INTO delivery_staff_capability_events
             (user_id, capability, event_type, previous_status, new_status, admin_user_id, reason, request_key, occurred_at)
             VALUES (?, ?, ?, ?, 'active', ?, ?, ?, NOW())"
        )->execute([$userId, $capability, $eventType, $prevStatus, $adminId, $reason, $requestKey]);

        recordAdminAudit($db, $adminId, 'staff_capability.' . $eventType, 'delivery_staff_capability', $userId, [
            'capability' => $capability, 'reason' => $reason,
        ]);
        $db->commit();
        successResponse(['message' => 'Capability ' . $eventType . '.']);
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }
}

function revokeStaffCapability(PDO $db): never {
    $adminId = adminActor($db);
    $body = adminPostBody();
    $userId = daPositiveId($body['user_id'] ?? null, 'staff user id');
    $capability = is_string($body['capability'] ?? null) ? $body['capability'] : '';
    if (!in_array($capability, BOOKIFY_STAFF_CAPABILITIES, true)) {
        errorResponse('Choose a valid delivery capability.', 422);
    }
    $reason = daReason($body['reason'] ?? null);
    $requestKey = daRequestKey($body);

    $db->beginTransaction();
    try {
        $replay = checkCapabilityEventReplay($db, $requestKey, [
            'user_id' => $userId,
            'capability' => $capability,
            'event_type' => 'revoked',
            'new_status' => 'inactive',
            'admin_user_id' => $adminId,
        ]);
        if ($replay !== null) {
            $db->rollBack();
            successResponse(['message' => 'Capability revocation already recorded.', 'idempotent_replay' => true]);
        }

        // Lock order: users -> delivery_staff_capabilities -> active assignments
        $userStmt = $db->prepare('SELECT id, role FROM users WHERE id = ? FOR UPDATE');
        $userStmt->execute([$userId]);
        $user = $userStmt->fetch(PDO::FETCH_ASSOC);
        if (!$user || $user['role'] !== 'staff') {
            $db->rollBack();
            errorResponse('Staff account not found.', 404);
        }

        $capStmt = $db->prepare('SELECT status FROM delivery_staff_capabilities WHERE user_id = ? AND capability = ? FOR UPDATE');
        $capStmt->execute([$userId, $capability]);
        $curStatus = $capStmt->fetchColumn();
        if ($curStatus !== 'active') {
            $db->rollBack();
            errorResponse('Only an active capability can be revoked.', 409);
        }

        if ($capability === 'delivery_driver') {
            $activeStmt = $db->prepare('SELECT id FROM shipment_assignments WHERE driver_user_id = ? AND active_slot = 1 FOR UPDATE');
            $activeStmt->execute([$userId]);
            if ($activeStmt->fetchColumn() !== false) {
                $db->rollBack();
                errorResponse('Close or reassign active driver assignments before revoking delivery_driver.', 409);
            }
        } elseif ($capability === 'cash_handler') {
            $activeStmt = $db->prepare('SELECT id FROM shipment_cod_cash_handler_assignments WHERE cash_handler_user_id = ? AND active_slot = 1 FOR UPDATE');
            $activeStmt->execute([$userId]);
            if ($activeStmt->fetchColumn() !== false) {
                $db->rollBack();
                errorResponse('End active cash-handler assignments before revoking cash_handler.', 409);
            }
        }

        $db->prepare(
            "UPDATE delivery_staff_capabilities
             SET status = 'inactive', revoked_by = ?, revoked_at = NOW(), revoke_reason = ?
             WHERE user_id = ? AND capability = ? AND status = 'active'"
        )->execute([$adminId, $reason, $userId, $capability]);

        $db->prepare(
            "INSERT INTO delivery_staff_capability_events
             (user_id, capability, event_type, previous_status, new_status, admin_user_id, reason, request_key, occurred_at)
             VALUES (?, ?, 'revoked', 'active', 'inactive', ?, ?, ?, NOW())"
        )->execute([$userId, $capability, $adminId, $reason, $requestKey]);

        recordAdminAudit($db, $adminId, 'staff_capability.revoked', 'delivery_staff_capability', $userId, [
            'capability' => $capability, 'reason' => $reason,
        ]);
        $db->commit();
        successResponse(['message' => 'Capability revoked.']);
    } catch (Throwable $e) {
        if ($db->inTransaction()) $db->rollBack();
        throw $e;
    }
}
