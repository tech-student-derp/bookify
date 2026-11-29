<?php
/** CLI-only, prepared-statement staging importer for a validated PSGC workbook. */
declare(strict_types=1);

if (PHP_SAPI !== 'cli') {
    http_response_code(404);
    exit;
}

$databaseOverride = null;
foreach (array_slice($argv, 1) as $argument) {
    if (str_starts_with($argument, '--database=')) {
        $databaseOverride = substr($argument, strlen('--database='));
    }
}
require_once __DIR__ . '/../config/env.php';
if ($databaseOverride !== null) {
    if (!preg_match('/^[A-Za-z0-9_$-]+$/D', $databaseOverride)) {
        fwrite(STDERR, "Unsafe database name override.\n");
        exit(2);
    }
    $_ENV['DB_NAME'] = $databaseOverride;
}
require_once __DIR__ . '/../config/database.php';

function importFail(string $message, int $code = 1): never {
    throw new RuntimeException($message, $code);
}

try {
    $request = json_decode(stream_get_contents(STDIN), true, 512, JSON_THROW_ON_ERROR);
    if (!is_array($request) || !isset($request['rows']) || !is_array($request['rows'])) {
        importFail('Missing validated dataset payload.');
    }
    foreach (['edition_code','release_name','release_date','source_url','source_filename','source_sha256','admin_id','record_count'] as $field) {
        if (!array_key_exists($field, $request)) importFail("Missing metadata field {$field}.");
    }
    if (!preg_match('/^[A-Za-z0-9._-]{1,40}$/D', (string) $request['edition_code'])
        || !preg_match('/^[a-f0-9]{64}$/D', (string) $request['source_sha256'])
        || count($request['rows']) !== (int) $request['record_count']) {
        importFail('Dataset metadata or row count failed validation.');
    }
    $seenCodes = [];
    $levels = ['region','province','city_municipality','sub_municipality','barangay','special_area'];
    $rowsByCode = [];
    foreach ($request['rows'] as $row) {
        if (!is_array($row) || !isset($row['code'], $row['name'], $row['level']) || !array_key_exists('parent_code', $row)) {
            importFail('A locality row is incomplete.');
        }
        $code = (string) $row['code'];
        if (!preg_match('/^[0-9]{10}$/D', $code) || trim((string) $row['name']) === '' || !in_array($row['level'], $levels, true)) {
            importFail("Invalid code, name, or level in locality row {$code}.");
        }
        $shapeIsValid = match ($row['level']) {
            'region' => substr($code, 2) === '00000000',
            'province', 'special_area' => substr($code, 5) === '00000',
            'city_municipality', 'sub_municipality' => substr($code, 7) === '000',
            'barangay' => true,
            default => false,
        };
        if (!$shapeIsValid) importFail("PSGC code {$code} is inconsistent with its geographic level.");
        if (isset($seenCodes[$code])) importFail("Duplicate PSGC code {$code}.");
        $seenCodes[$code] = true;
        $rowsByCode[$code] = $row;
    }
    foreach ($request['rows'] as $row) {
        $parentCode = $row['parent_code'] === null ? null : (string) $row['parent_code'];
        $level = (string) $row['level'];
        if ($level === 'region' || $level === 'special_area') {
            if ($parentCode !== null) importFail("Root/special PSGC {$row['code']} cannot have an inferred parent.");
            continue;
        }
        if ($parentCode === null || !isset($rowsByCode[$parentCode]) || !preg_match('/^[0-9]{10}$/D', $parentCode)) {
            importFail("Missing or invalid parent for PSGC {$row['code']}.");
        }
        $parentLevel = (string) $rowsByCode[$parentCode]['level'];
        $allowedParents = [
            'province' => ['region'],
            'city_municipality' => ['region','province','special_area'],
            'sub_municipality' => ['city_municipality'],
            'barangay' => ['city_municipality','sub_municipality'],
        ][$level];
        if (!in_array($parentLevel, $allowedParents, true)) {
            importFail("Invalid parent level for PSGC {$row['code']}.");
        }
    }

    $db = getDB();
    $adminId = (int) $request['admin_id'];
    $admin = $db->prepare('SELECT role FROM users WHERE id = ? LIMIT 1');
    $admin->execute([$adminId]);
    if ($admin->fetchColumn() !== 'admin') importFail('The importer must be an existing administrator account.');
    $hasAccountStatus = $db->prepare(
        "SELECT COUNT(*) FROM information_schema.COLUMNS
         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'users' AND COLUMN_NAME = 'account_status'"
    );
    $hasAccountStatus->execute();
    if ((int) $hasAccountStatus->fetchColumn() > 0) {
        $activeAdmin = $db->prepare("SELECT COUNT(*) FROM users WHERE id = ? AND role = 'admin' AND account_status = 'active'");
        $activeAdmin->execute([$adminId]);
        if ((int) $activeAdmin->fetchColumn() !== 1) importFail('The administrator account is not active.');
    }

    $db->beginTransaction();
    $sameEdition = $db->prepare('SELECT id, source_sha256, status FROM psgc_dataset_versions WHERE edition_code = ? FOR UPDATE');
    $sameEdition->execute([(string) $request['edition_code']]);
    $edition = $sameEdition->fetch(PDO::FETCH_ASSOC);
    if ($edition) {
        if (hash_equals((string) $edition['source_sha256'], (string) $request['source_sha256'])) {
            $db->commit();
            echo json_encode(['success' => true, 'idempotent' => true, 'dataset_version_id' => (int) $edition['id'], 'status' => $edition['status']], JSON_UNESCAPED_UNICODE) . "\n";
            exit(0);
        }
        importFail('This edition code already exists with a different workbook checksum.');
    }
    $sameHash = $db->prepare('SELECT id, edition_code, status FROM psgc_dataset_versions WHERE source_sha256 = ? FOR UPDATE');
    $sameHash->execute([(string) $request['source_sha256']]);
    $duplicateSource = $sameHash->fetch(PDO::FETCH_ASSOC);
    if ($duplicateSource) {
        if ((string) $duplicateSource['edition_code'] === (string) $request['edition_code']) {
            $db->commit();
            echo json_encode(['success' => true, 'idempotent' => true, 'dataset_version_id' => (int) $duplicateSource['id'], 'status' => $duplicateSource['status']], JSON_UNESCAPED_UNICODE) . "\n";
            exit(0);
        }
        importFail('This workbook checksum is already registered under another edition code.');
    }

    $activeDataset = $db->query("SELECT id FROM psgc_dataset_versions WHERE status = 'active' LIMIT 1 FOR UPDATE")->fetchColumn();
    $oldRows = [];
    if ($activeDataset !== false) {
        $oldStmt = $db->prepare(
            "SELECT v.id, v.entity_id, v.psgc_code, v.name, v.geographic_level,
                    parent.psgc_code AS parent_code
             FROM locality_versions v
             LEFT JOIN locality_versions parent ON parent.id = v.parent_version_id
             INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
             WHERE v.dataset_version_id = ? AND v.mapping_status = 'reviewed'"
        );
        $oldStmt->execute([(int) $activeDataset]);
        foreach ($oldStmt->fetchAll(PDO::FETCH_ASSOC) as $old) $oldRows[$old['psgc_code']] = $old;
    }

    $summary = json_encode([
        'validated_by' => 'tools/import_psgc.py',
        'source' => 'PSA PSGC workbook',
        'level_counts' => $request['level_counts'] ?? [],
        'identity_policy' => 'Exact code/name/level/parent matches to an active version are reused; names alone never establish identity.',
        'activation' => 'Manual review and activation required.',
    ], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
    $insertDataset = $db->prepare(
        "INSERT INTO psgc_dataset_versions
          (edition_code, release_name, release_date, as_of_date, source_url, source_filename,
           source_sha256, imported_by, status, record_count, validation_summary)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'staged', ?, ?)"
    );
    $insertDataset->execute([
        (string) $request['edition_code'],
        (string) $request['release_name'],
        (string) $request['release_date'],
        $request['as_of_date'] ?? null,
        (string) $request['source_url'],
        mb_substr(basename((string) $request['source_filename']), 0, 255),
        (string) $request['source_sha256'],
        $adminId,
        (int) $request['record_count'],
        $summary,
    ]);
    $datasetId = (int) $db->lastInsertId();

    $insertRow = $db->prepare(
        'INSERT INTO locality_versions
          (dataset_version_id, entity_id, psgc_code, name, geographic_level, parent_version_id, mapping_status)
         VALUES (?, ?, ?, ?, ?, ?, ?)'
    );
    $versionIdsByCode = [];
    $incomingCodes = [];
    $oldByCode = $oldRows;
    foreach ($request['rows'] as $row) {
        if (!is_array($row) || !isset($row['code'], $row['name'], $row['level']) || !array_key_exists('parent_code', $row)) {
            importFail('A locality row is incomplete.');
        }
        $code = (string) $row['code'];
        $incomingCodes[$code] = true;
        $old = $oldByCode[$code] ?? null;
        $unchanged = $old
            && (string) $old['name'] === (string) $row['name']
            && (string) $old['geographic_level'] === (string) $row['level']
            && (($old['parent_code'] === null ? null : (string) $old['parent_code']) === ($row['parent_code'] === null ? null : (string) $row['parent_code']));
        $entityId = $unchanged ? (int) $old['entity_id'] : null;
        $mappingStatus = $unchanged ? 'reviewed' : 'pending_review';
        $parentId = $row['parent_code'] === null ? null : ($versionIdsByCode[(string) $row['parent_code']] ?? null);
        if ($row['parent_code'] !== null && $parentId === null) importFail("Parent {$row['parent_code']} was not inserted before {$code}.");
        $insertRow->execute([$datasetId, $entityId, $code, (string) $row['name'], (string) $row['level'], $parentId, $mappingStatus]);
        $versionIdsByCode[$code] = (int) $db->lastInsertId();
    }

    if ($activeDataset !== false) {
        $retirement = $db->prepare(
            "INSERT INTO locality_continuity_reviews
              (from_dataset_version_id, to_dataset_version_id, from_entity_id, to_entity_id,
               relationship, rationale, review_status)
             VALUES (?, ?, ?, NULL, 'retired', ?, 'pending')"
        );
        foreach ($oldRows as $code => $old) {
            if (!isset($incomingCodes[$code])) {
                $retirement->execute([
                    (int) $activeDataset,
                    $datasetId,
                    (int) $old['entity_id'],
                    "PSGC code {$code} is absent from the staged edition; confirm retirement or record an explicit continuity mapping.",
                ]);
            }
        }
    }

    $db->commit();
    $pendingMappingStmt = $db->prepare("SELECT COUNT(*) FROM locality_versions WHERE dataset_version_id = ? AND mapping_status = 'pending_review'");
    $pendingMappingStmt->execute([$datasetId]);
    $pendingRetirementStmt = $db->prepare("SELECT COUNT(*) FROM locality_continuity_reviews WHERE to_dataset_version_id = ? AND relationship = 'retired' AND review_status = 'pending'");
    $pendingRetirementStmt->execute([$datasetId]);
    echo json_encode([
        'success' => true,
        'idempotent' => false,
        'dataset_version_id' => $datasetId,
        'status' => 'staged',
        'record_count' => (int) $request['record_count'],
        'unreviewed_mappings' => (int) $pendingMappingStmt->fetchColumn(),
        'pending_retirement_reviews' => (int) $pendingRetirementStmt->fetchColumn(),
    ], JSON_UNESCAPED_UNICODE) . "\n";
} catch (Throwable $error) {
    if (isset($db) && $db instanceof PDO && $db->inTransaction()) $db->rollBack();
    fwrite(STDERR, 'PSGC import error: ' . $error->getMessage() . "\n");
    exit($error->getCode() > 0 && $error->getCode() < 256 ? $error->getCode() : 1);
}
