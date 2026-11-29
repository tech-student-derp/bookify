<?php
/** CLI-only administrative review, approval, and activation for staged PSGC data. */
declare(strict_types=1);

if (PHP_SAPI !== 'cli') {
    http_response_code(404);
    exit;
}

$options = [];
foreach (array_slice($argv, 1) as $argument) {
    if (!str_starts_with($argument, '--') || !str_contains($argument, '=')) continue;
    [$key, $value] = explode('=', substr($argument, 2), 2);
    $options[$key] = $value;
}
$databaseOverride = $options['database'] ?? null;
require_once __DIR__ . '/../config/env.php';
if ($databaseOverride !== null) {
    if (!preg_match('/^[A-Za-z0-9_$-]+$/D', $databaseOverride)) {
        fwrite(STDERR, "Unsafe database name override.\n"); exit(2);
    }
    $_ENV['DB_NAME'] = $databaseOverride;
}
require_once __DIR__ . '/../config/database.php';

function reviewFail(string $message): never { throw new RuntimeException($message); }

try {
    $action = $options['action'] ?? '';
    $versionId = (int) ($options['version-id'] ?? 0);
    $adminId = (int) ($options['admin-id'] ?? 0);
    if ($versionId <= 0 || $adminId <= 0) reviewFail('Provide positive --version-id and --admin-id values.');
    $db = getDB();
    $actor = $db->prepare('SELECT role FROM users WHERE id = ? LIMIT 1');
    $actor->execute([$adminId]);
    if ($actor->fetchColumn() !== 'admin') reviewFail('Only an administrator account can review or activate PSGC datasets.');
    $statusColumn = $db->prepare(
        "SELECT COUNT(*) FROM information_schema.COLUMNS
         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'users' AND COLUMN_NAME = 'account_status'"
    );
    $statusColumn->execute();
    if ((int) $statusColumn->fetchColumn() > 0) {
        $activeActor = $db->prepare("SELECT COUNT(*) FROM users WHERE id = ? AND role = 'admin' AND account_status = 'active'");
        $activeActor->execute([$adminId]);
        if ((int) $activeActor->fetchColumn() !== 1) reviewFail('Administrator account is not active.');
    }

    $db->beginTransaction();
    $datasetStmt = $db->prepare('SELECT * FROM psgc_dataset_versions WHERE id = ? FOR UPDATE');
    $datasetStmt->execute([$versionId]);
    $dataset = $datasetStmt->fetch(PDO::FETCH_ASSOC);
    if (!$dataset) reviewFail('Dataset version was not found.');
    if (in_array($dataset['status'], ['active','retired','rejected'], true)) reviewFail('This dataset version cannot be reviewed in its current status.');

    if ($action === 'initial-baseline') {
        $active = $db->query("SELECT id FROM psgc_dataset_versions WHERE status = 'active' LIMIT 1 FOR UPDATE")->fetchColumn();
        if ($active !== false) reviewFail('Initial-baseline review is allowed only before any locality dataset is active.');
        $count = $db->prepare('SELECT COUNT(*) FROM locality_versions WHERE dataset_version_id = ?');
        $count->execute([$versionId]);
        $entityCount = (int) $count->fetchColumn();
        if ($entityCount === 0) reviewFail('Dataset has no locality rows.');
        $insertEntity = $db->prepare('INSERT INTO locality_entities (geographic_level, status) VALUES (?, \'pending_review\')');
        $mapRow = $db->prepare("UPDATE locality_versions SET entity_id = ?, mapping_status = 'reviewed' WHERE id = ? AND entity_id IS NULL");
        $rows = $db->prepare('SELECT id, geographic_level FROM locality_versions WHERE dataset_version_id = ? AND entity_id IS NULL ORDER BY id');
        $rows->execute([$versionId]);
        foreach ($rows->fetchAll(PDO::FETCH_ASSOC) as $row) {
            $insertEntity->execute([$row['geographic_level']]);
            $mapRow->execute([(int) $db->lastInsertId(), (int) $row['id']]);
        }
        $db->prepare("UPDATE psgc_dataset_versions SET status = 'reviewing' WHERE id = ?")->execute([$versionId]);
        $db->commit();
        echo "Initial PSGC baseline mapped to pending entities; dataset remains inactive. Review the release, then run approve and activate.\n";
        exit(0);
    }

    $activeVersionStmt = $db->query("SELECT id FROM psgc_dataset_versions WHERE status = 'active' LIMIT 1 FOR UPDATE");
    $activeVersionId = $activeVersionStmt->fetchColumn();

    if ($action === 'map') {
        $code = (string) ($options['code'] ?? '');
        $relationship = (string) ($options['relationship'] ?? '');
        $fromCode = isset($options['from-code']) ? (string) $options['from-code'] : null;
        $rationale = trim((string) ($options['rationale'] ?? ''));
        if (!preg_match('/^[0-9]{10}$/D', $code) || strlen($rationale) < 8) reviewFail('Map requires a 10-digit --code and a meaningful --rationale.');
        $targetStmt = $db->prepare('SELECT id, entity_id, geographic_level, mapping_status FROM locality_versions WHERE dataset_version_id = ? AND psgc_code = ? FOR UPDATE');
        $targetStmt->execute([$versionId, $code]);
        $target = $targetStmt->fetch(PDO::FETCH_ASSOC);
        if (!$target || $target['mapping_status'] !== 'pending_review' || $target['entity_id'] !== null) reviewFail('Target locality must be an unresolved row in this staged dataset.');

        $entityId = isset($options['entity-id']) ? (int) $options['entity-id'] : 0;
        $isNew = ($options['new-entity'] ?? '') === 'yes';
        if (($entityId > 0) === $isNew) reviewFail('Choose exactly one: --new-entity=yes or a positive --entity-id.');
        if (!$isNew && $fromCode === null) reviewFail('Reusing a persistent entity requires an explicit --from-code continuity decision.');
        if ($isNew) {
            $create = $db->prepare("INSERT INTO locality_entities (geographic_level, status) VALUES (?, 'pending_review')");
            $create->execute([$target['geographic_level']]);
            $entityId = (int) $db->lastInsertId();
        } else {
            $entityStmt = $db->prepare('SELECT geographic_level FROM locality_entities WHERE id = ? FOR UPDATE');
            $entityStmt->execute([$entityId]);
            $entityLevel = $entityStmt->fetchColumn();
            if ($entityLevel === false || $entityLevel !== $target['geographic_level']) reviewFail('Selected entity does not exist or has a different geographic level.');
        }
        $map = $db->prepare("UPDATE locality_versions SET entity_id = ?, mapping_status = 'reviewed' WHERE id = ? AND mapping_status = 'pending_review' AND entity_id IS NULL");
        $map->execute([$entityId, (int) $target['id']]);
        if ($map->rowCount() !== 1) reviewFail('The locality mapping changed while it was being reviewed.');

        if ($fromCode !== null) {
            if (!in_array($relationship, ['renamed','code_changed','reparented','merged_into','split_into'], true)) reviewFail('A valid continuity --relationship is required with --from-code.');
            $sourceStmt = $db->prepare(
                'SELECT v.entity_id, e.geographic_level FROM locality_versions v
                 INNER JOIN locality_entities e ON e.id = v.entity_id
                 WHERE v.dataset_version_id = ? AND v.psgc_code = ? AND v.mapping_status = \'reviewed\' FOR UPDATE'
            );
            $sourceStmt->execute([(int) $activeVersionId, $fromCode]);
            $source = $sourceStmt->fetch(PDO::FETCH_ASSOC);
            if ($activeVersionId === false || !$source) reviewFail('Continuity source code is not present in the active dataset.');
            if ($source['geographic_level'] !== $target['geographic_level']) reviewFail('Continuity links must preserve the geographic level.');
            if (!$isNew && (int) $source['entity_id'] !== $entityId) reviewFail('The selected entity does not match the explicitly selected continuity source. Use --action=link for an additional merge/split relationship.');
            $sourceEntity = (int) $source['entity_id'];
            $pendingRetire = $db->prepare(
                "UPDATE locality_continuity_reviews
                 SET to_entity_id = ?, relationship = ?, rationale = ?, review_status = 'approved', reviewed_by = ?, reviewed_at = NOW()
                 WHERE from_dataset_version_id = ? AND to_dataset_version_id = ? AND from_entity_id = ?
                   AND relationship = 'retired' AND review_status = 'pending'"
            );
            $pendingRetire->execute([$entityId, $relationship, $rationale, $adminId, (int) $activeVersionId, $versionId, $sourceEntity]);
            if ($pendingRetire->rowCount() === 0) {
                $continuity = $db->prepare(
                    "INSERT INTO locality_continuity_reviews
                      (from_dataset_version_id, to_dataset_version_id, from_entity_id, to_entity_id,
                       relationship, rationale, review_status, reviewed_by, reviewed_at)
                     VALUES (?, ?, ?, ?, ?, ?, 'approved', ?, NOW())"
                );
                $continuity->execute([(int) $activeVersionId, $versionId, $sourceEntity, $entityId, $relationship, $rationale, $adminId]);
            }
        }
        $db->prepare("UPDATE psgc_dataset_versions SET status = 'reviewing' WHERE id = ? AND status = 'staged'")->execute([$versionId]);
        $db->commit();
        echo "Reviewed mapping for {$code}; dataset remains inactive.\n";
        exit(0);
    }

    if ($action === 'link') {
        $targetCode = (string) ($options['code'] ?? '');
        $fromCode = (string) ($options['from-code'] ?? '');
        $relationship = (string) ($options['relationship'] ?? '');
        $rationale = trim((string) ($options['rationale'] ?? ''));
        if (!preg_match('/^[0-9]{10}$/D', $targetCode) || !preg_match('/^[0-9]{10}$/D', $fromCode) || strlen($rationale) < 8
            || !in_array($relationship, ['renamed','code_changed','reparented','merged_into','split_into'], true)) {
            reviewFail('Link requires target --code, --from-code, continuity --relationship, and a meaningful --rationale.');
        }
        if ($activeVersionId === false) reviewFail('There is no active source dataset for continuity review.');
        $targetStmt = $db->prepare(
            'SELECT v.entity_id, e.geographic_level FROM locality_versions v
             INNER JOIN locality_entities e ON e.id = v.entity_id
             WHERE v.dataset_version_id = ? AND v.psgc_code = ? AND v.mapping_status = \'reviewed\' FOR UPDATE'
        );
        $targetStmt->execute([$versionId, $targetCode]);
        $target = $targetStmt->fetch(PDO::FETCH_ASSOC);
        $sourceStmt = $db->prepare(
            'SELECT v.entity_id, e.geographic_level FROM locality_versions v
             INNER JOIN locality_entities e ON e.id = v.entity_id
             WHERE v.dataset_version_id = ? AND v.psgc_code = ? AND v.mapping_status = \'reviewed\' FOR UPDATE'
        );
        $sourceStmt->execute([(int) $activeVersionId, $fromCode]);
        $source = $sourceStmt->fetch(PDO::FETCH_ASSOC);
        if (!$target || !$source) reviewFail('Both continuity codes must resolve to reviewed entries in their datasets.');
        if ($target['geographic_level'] !== $source['geographic_level']) reviewFail('Continuity links must preserve the geographic level.');
        $resolveRetirement = $db->prepare(
            "UPDATE locality_continuity_reviews
             SET to_entity_id = ?, relationship = ?, rationale = ?, review_status = 'approved', reviewed_by = ?, reviewed_at = NOW()
             WHERE from_dataset_version_id = ? AND to_dataset_version_id = ? AND from_entity_id = ?
               AND relationship = 'retired' AND review_status = 'pending'"
        );
        $resolveRetirement->execute([(int) $target['entity_id'], $relationship, $rationale, $adminId, (int) $activeVersionId, $versionId, (int) $source['entity_id']]);
        if ($resolveRetirement->rowCount() === 0) {
            $alreadyLinked = $db->prepare(
                'SELECT COUNT(*) FROM locality_continuity_reviews
                 WHERE from_dataset_version_id = ? AND to_dataset_version_id = ?
                   AND from_entity_id = ? AND to_entity_id = ? AND relationship = ?'
            );
            $alreadyLinked->execute([(int) $activeVersionId, $versionId, (int) $source['entity_id'], (int) $target['entity_id'], $relationship]);
            if ((int) $alreadyLinked->fetchColumn() > 0) reviewFail('This continuity mapping has already been recorded.');
            $insert = $db->prepare(
                "INSERT INTO locality_continuity_reviews
                  (from_dataset_version_id, to_dataset_version_id, from_entity_id, to_entity_id,
                   relationship, rationale, review_status, reviewed_by, reviewed_at)
                 VALUES (?, ?, ?, ?, ?, ?, 'approved', ?, NOW())"
            );
            $insert->execute([(int) $activeVersionId, $versionId, (int) $source['entity_id'], (int) $target['entity_id'], $relationship, $rationale, $adminId]);
        }
        $db->commit();
        echo "Recorded continuity link {$fromCode} -> {$targetCode}.\n";
        exit(0);
    }

    if ($action === 'retire') {
        $fromCode = (string) ($options['from-code'] ?? '');
        $rationale = trim((string) ($options['rationale'] ?? ''));
        if ($activeVersionId === false || !preg_match('/^[0-9]{10}$/D', $fromCode) || strlen($rationale) < 8) reviewFail('Retire requires an active source, 10-digit --from-code, and a meaningful --rationale.');
        $sourceStmt = $db->prepare('SELECT entity_id FROM locality_versions WHERE dataset_version_id = ? AND psgc_code = ? AND mapping_status = \'reviewed\'');
        $sourceStmt->execute([(int) $activeVersionId, $fromCode]);
        $sourceEntity = $sourceStmt->fetchColumn();
        if ($sourceEntity === false || $sourceEntity === null) reviewFail('Retirement source code was not found in the active dataset.');
        $retire = $db->prepare(
            "UPDATE locality_continuity_reviews
             SET rationale = ?, review_status = 'approved', reviewed_by = ?, reviewed_at = NOW()
             WHERE from_dataset_version_id = ? AND to_dataset_version_id = ? AND from_entity_id = ?
               AND relationship = 'retired' AND review_status = 'pending'"
        );
        $retire->execute([$rationale, $adminId, (int) $activeVersionId, $versionId, (int) $sourceEntity]);
        if ($retire->rowCount() !== 1) reviewFail('No pending retirement review exists for that source code.');
        $db->prepare("UPDATE psgc_dataset_versions SET status = 'reviewing' WHERE id = ? AND status = 'staged'")->execute([$versionId]);
        $db->commit();
        echo "Recorded explicit retirement for {$fromCode}.\n";
        exit(0);
    }

    if ($action === 'approve') {
        $pendingMappings = $db->prepare(
            "SELECT COUNT(*) FROM locality_versions WHERE dataset_version_id = ?
             AND (entity_id IS NULL OR mapping_status <> 'reviewed')"
        );
        $pendingMappings->execute([$versionId]);
        if ((int) $pendingMappings->fetchColumn() !== 0) reviewFail('Resolve every locality mapping before approving the dataset.');
        $pendingContinuity = $db->prepare(
            "SELECT COUNT(*) FROM locality_continuity_reviews WHERE to_dataset_version_id = ? AND review_status = 'pending'"
        );
        $pendingContinuity->execute([$versionId]);
        if ((int) $pendingContinuity->fetchColumn() !== 0) reviewFail('Resolve every pending continuity or retirement review before approving the dataset.');
        $count = $db->prepare('SELECT COUNT(*) FROM locality_versions WHERE dataset_version_id = ?');
        $count->execute([$versionId]);
        if ((int) $count->fetchColumn() !== (int) $dataset['record_count']) reviewFail('Staged locality count does not match the import manifest.');
        $db->prepare("UPDATE psgc_dataset_versions SET status = 'approved', approved_by = ?, approved_at = NOW() WHERE id = ?")->execute([$adminId, $versionId]);
        $db->commit();
        echo "Dataset approved. It is still inactive; run activate explicitly after review.\n";
        exit(0);
    }

    if ($action === 'activate') {
        if ($dataset['status'] !== 'approved') reviewFail('Only an approved dataset may be activated.');
        $pendingMappings = $db->prepare(
            "SELECT COUNT(*) FROM locality_versions WHERE dataset_version_id = ?
             AND (entity_id IS NULL OR mapping_status <> 'reviewed')"
        );
        $pendingMappings->execute([$versionId]);
        $pendingReviews = $db->prepare("SELECT COUNT(*) FROM locality_continuity_reviews WHERE to_dataset_version_id = ? AND review_status = 'pending'");
        $pendingReviews->execute([$versionId]);
        if ((int) $pendingMappings->fetchColumn() !== 0 || (int) $pendingReviews->fetchColumn() !== 0) reviewFail('Dataset has unresolved locality or continuity reviews.');
        $db->prepare("UPDATE psgc_dataset_versions SET status = 'retired', retired_by = ?, retired_at = NOW() WHERE status = 'active'")->execute([$adminId]);
        $db->prepare(
            "UPDATE locality_entities e
             SET e.status = 'retired', e.retired_at = NOW()
             WHERE e.status = 'active' AND NOT EXISTS (
               SELECT 1 FROM locality_versions v WHERE v.dataset_version_id = ? AND v.entity_id = e.id
             )"
        )->execute([$versionId]);
        $db->prepare(
            "UPDATE locality_entities e
             INNER JOIN locality_versions v ON v.entity_id = e.id AND v.dataset_version_id = ?
             SET e.status = 'active', e.retired_at = NULL"
        )->execute([$versionId]);
        $activate = $db->prepare("UPDATE psgc_dataset_versions SET status = 'active', activated_by = ?, activated_at = NOW() WHERE id = ? AND status = 'approved'");
        $activate->execute([$adminId, $versionId]);
        if ($activate->rowCount() !== 1) reviewFail('Dataset state changed before activation.');
        $db->commit();
        echo "Approved PSGC dataset activated. The previous active edition is now retired.\n";
        exit(0);
    }

    reviewFail('Unknown action. Use initial-baseline, map, link, retire, approve, or activate.');
} catch (Throwable $error) {
    if (isset($db) && $db instanceof PDO && $db->inTransaction()) $db->rollBack();
    fwrite(STDERR, 'PSGC review error: ' . $error->getMessage() . "\n");
    exit(1);
}
