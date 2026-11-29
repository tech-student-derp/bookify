<?php
/** Public, read-only lookup for the currently approved PSGC locality dataset. */
declare(strict_types=1);

ob_start();
require_once __DIR__ . '/../config/env.php';
require_once __DIR__ . '/../utils/response.php';
require_once __DIR__ . '/../config/database.php';

set_exception_handler(static function (Throwable $error): void {
    error_log('Locality lookup error: ' . $error->getMessage());
    errorResponse('Locality data is temporarily unavailable.', 503);
});

requireMethod('GET');
$db = getDB();
$action = is_string($_GET['action'] ?? null) ? $_GET['action'] : 'regions';
$readableActions = ['regions', 'provinces', 'special-areas', 'cities', 'barangays'];
if (!in_array($action, $readableActions, true)) errorResponse('Unknown locality lookup.', 404);
requireLocalityLookupSchema($db);

$versionStmt = $db->query(
    "SELECT id, edition_code, release_name, release_date, as_of_date
     FROM psgc_dataset_versions WHERE status = 'active' LIMIT 1"
);
$version = $versionStmt->fetch(PDO::FETCH_ASSOC);
if (!$version) errorResponse('No approved locality dataset is active yet.', 503, ['code' => 'locality_dataset_unavailable']);
$versionId = (int) $version['id'];

if ($action === 'regions') {
    $stmt = $db->prepare(
        "SELECT v.psgc_code AS code, v.name, v.geographic_level AS level
         FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
         WHERE v.dataset_version_id = ? AND v.geographic_level = 'region'
           AND v.mapping_status = 'reviewed'
         ORDER BY v.psgc_code"
    );
    $stmt->execute([$versionId]);
    successResponse(['dataset' => localityVersionPayload($version), 'localities' => $stmt->fetchAll(PDO::FETCH_ASSOC)]);
}

$parentCode = $_GET['parent_code'] ?? null;
if (!is_string($parentCode) || !preg_match('/^[0-9]{10}$/D', $parentCode)) {
    errorResponse('A valid 10-digit parent PSGC code is required.', 422, ['code' => 'invalid_parent_code']);
}

$parent = findActiveLocalityByCode($db, $versionId, $parentCode);
if (!$parent) errorResponse('Parent locality not found in the active dataset.', 404, ['code' => 'parent_locality_not_found']);

if ($action === 'special-areas') {
    if ($parent['geographic_level'] !== 'region') {
        errorResponse('Special areas must be looked up under a region.', 422, ['code' => 'invalid_parent_level']);
    }
    // PSA structural group codes retain the two-digit region slot. Phase 1
    // stores these groups as roots, so use the official code slot, not names.
    $stmt = $db->prepare(
        "SELECT v.psgc_code AS code, v.name, v.geographic_level AS level
         FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
         WHERE v.dataset_version_id = ? AND v.geographic_level = 'special_area'
           AND v.mapping_status = 'reviewed' AND LEFT(v.psgc_code, 2) = LEFT(?, 2)
         ORDER BY v.name, v.psgc_code"
    );
    $stmt->execute([$versionId, $parentCode]);
    successResponse(['dataset' => localityVersionPayload($version), 'parent_code' => $parentCode, 'localities' => $stmt->fetchAll(PDO::FETCH_ASSOC)]);
}

if ($action === 'provinces') {
    if ($parent['geographic_level'] !== 'region') {
        errorResponse('Provinces must be looked up under a region.', 422, ['code' => 'invalid_parent_level']);
    }
    $stmt = $db->prepare(
        "SELECT v.psgc_code AS code, v.name, v.geographic_level AS level
         FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
         WHERE v.dataset_version_id = ? AND v.parent_version_id = ?
           AND v.geographic_level = 'province' AND v.mapping_status = 'reviewed'
         ORDER BY v.name, v.psgc_code"
    );
    $stmt->execute([$versionId, (int) $parent['id']]);
    successResponse(['dataset' => localityVersionPayload($version), 'parent_code' => $parentCode, 'localities' => $stmt->fetchAll(PDO::FETCH_ASSOC)]);
}

if ($action === 'cities') {
    if (!in_array($parent['geographic_level'], ['region', 'province', 'special_area'], true)) {
        errorResponse('Cities and municipalities must be looked up under a region, province, or PSGC special area.', 422, ['code' => 'invalid_parent_level']);
    }
    $stmt = $db->prepare(
        "SELECT v.psgc_code AS code, v.name, v.geographic_level AS level
         FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
         WHERE v.dataset_version_id = ? AND v.parent_version_id = ?
           AND v.geographic_level = 'city_municipality' AND v.mapping_status = 'reviewed'
         ORDER BY v.name, v.psgc_code"
    );
    $stmt->execute([$versionId, (int) $parent['id']]);
    successResponse(['dataset' => localityVersionPayload($version), 'parent_code' => $parentCode, 'localities' => $stmt->fetchAll(PDO::FETCH_ASSOC)]);
}

if (!in_array($parent['geographic_level'], ['city_municipality', 'sub_municipality'], true)) {
    errorResponse('Barangays must be looked up under a city, municipality, or sub-municipality.', 422, ['code' => 'invalid_parent_level']);
}

$stmt = $db->prepare(
    "WITH RECURSIVE descendants AS (
       SELECT id, dataset_version_id, entity_id, psgc_code, name, geographic_level, parent_version_id, mapping_status
       FROM locality_versions WHERE id = ? AND dataset_version_id = ?
       UNION ALL
       SELECT child.id, child.dataset_version_id, child.entity_id, child.psgc_code, child.name,
              child.geographic_level, child.parent_version_id, child.mapping_status
       FROM locality_versions child
       INNER JOIN descendants parent ON child.parent_version_id = parent.id
       WHERE child.dataset_version_id = ?
     )
     SELECT d.psgc_code AS code, d.name, d.geographic_level AS level
     FROM descendants d
     INNER JOIN locality_entities e ON e.id = d.entity_id AND e.status = 'active'
     WHERE d.geographic_level = 'barangay' AND d.mapping_status = 'reviewed'
     ORDER BY d.name, d.psgc_code"
);
$stmt->execute([(int) $parent['id'], $versionId, $versionId]);
successResponse(['dataset' => localityVersionPayload($version), 'parent_code' => $parentCode, 'localities' => $stmt->fetchAll(PDO::FETCH_ASSOC)]);

function requireLocalityLookupSchema(PDO $db): void {
    $stmt = $db->prepare(
        "SELECT COUNT(*) FROM information_schema.TABLES
         WHERE TABLE_SCHEMA = DATABASE()
           AND TABLE_NAME IN ('psgc_dataset_versions','locality_entities','locality_versions')"
    );
    $stmt->execute();
    if ((int) $stmt->fetchColumn() !== 3) {
        errorResponse('Apply the PSGC locality foundation migration to enable locality lookups.', 503, ['code' => 'migration_required']);
    }
}

function findActiveLocalityByCode(PDO $db, int $versionId, string $code): array|false {
    $stmt = $db->prepare(
        "SELECT v.id, v.entity_id, v.geographic_level
         FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
         WHERE v.dataset_version_id = ? AND v.psgc_code = ? AND v.mapping_status = 'reviewed'
         LIMIT 1"
    );
    $stmt->execute([$versionId, $code]);
    return $stmt->fetch(PDO::FETCH_ASSOC);
}

function localityVersionPayload(array $version): array {
    return [
        'edition_code' => (string) $version['edition_code'],
        'release_name' => (string) $version['release_name'],
        'release_date' => $version['release_date'],
        'as_of_date' => $version['as_of_date'],
    ];
}
