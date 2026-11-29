<?php
/** Shared schema, locality, and listing-assignment rules for fulfillment locations. */
declare(strict_types=1);

function fulfillmentLocationSchemaReady(PDO $db): bool {
    $stmt = $db->prepare(
        "SELECT COUNT(*) FROM information_schema.TABLES
         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'fulfillment_locations'"
    );
    $stmt->execute();
    if ((int) $stmt->fetchColumn() !== 1) return false;
    $column = $db->prepare(
        "SELECT COUNT(*) FROM information_schema.COLUMNS
         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'book_listings'
           AND COLUMN_NAME = 'fulfillment_location_id'"
    );
    $column->execute();
    return (int) $column->fetchColumn() === 1;
}

function requireFulfillmentLocationSchema(PDO $db): void {
    if (!fulfillmentLocationSchemaReady($db)) {
        errorResponse('Apply the Phase 1 locality migration and Phase 2 fulfillment-location migration first.', 503, ['code' => 'fulfillment_migration_required']);
    }
}

function requireEligibleFulfillmentSeller(PDO $db, int $sellerId): void {
    $stmt = $db->prepare(
        "SELECT COUNT(*) FROM users u
         INNER JOIN seller_applications a ON a.user_id = u.id
         WHERE u.id = ? AND u.role = 'seller' AND u.account_status = 'active'
           AND u.is_verified = 1 AND a.status = 'approved'"
    );
    $stmt->execute([$sellerId]);
    if ((int) $stmt->fetchColumn() !== 1) {
        errorResponse('Only active, verified, approved sellers can manage fulfillment locations.', 403);
    }
}

/** Resolve code selectors to stable Phase 1 entity IDs after checking the active edition's hierarchy. */
function resolveFulfillmentLocality(PDO $db, array $body): array {
    $regionCode = fulfillmentPsgcCode($body['region_code'] ?? null, 'region');
    $provinceRaw = $body['province_code'] ?? '';
    if (!is_string($provinceRaw)) errorResponse('Invalid province selection.', 422);
    $provinceCode = trim($provinceRaw);
    if ($provinceCode !== '' && !preg_match('/^[0-9]{10}$/D', $provinceCode)) errorResponse('Choose a valid province.', 422);
    $cityCode = fulfillmentPsgcCode($body['locality_code'] ?? null, 'city or municipality');
    $barangayRaw = $body['barangay_code'] ?? '';
    if (!is_string($barangayRaw)) errorResponse('Invalid barangay selection.', 422);
    $barangayCode = trim($barangayRaw);
    if ($barangayCode !== '' && !preg_match('/^[0-9]{10}$/D', $barangayCode)) errorResponse('Choose a valid barangay.', 422);

    $datasetId = $db->query("SELECT id FROM psgc_dataset_versions WHERE status = 'active' LIMIT 1")->fetchColumn();
    if ($datasetId === false) errorResponse('No reviewed PSGC dataset is active. Configure locality data before adding a fulfillment location.', 503, ['code' => 'locality_dataset_unavailable']);
    $datasetId = (int) $datasetId;

    $cityStmt = $db->prepare(
        "SELECT v.id, v.entity_id, v.psgc_code, v.parent_version_id,
                parent.psgc_code AS parent_code, parent.geographic_level AS parent_level,
                parent.entity_id AS parent_entity_id,
                grandparent.psgc_code AS grandparent_code, grandparent.geographic_level AS grandparent_level
         FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
         LEFT JOIN locality_versions parent ON parent.id = v.parent_version_id AND parent.dataset_version_id = v.dataset_version_id
         LEFT JOIN locality_versions grandparent ON grandparent.id = parent.parent_version_id AND grandparent.dataset_version_id = v.dataset_version_id
         WHERE v.dataset_version_id = ? AND v.psgc_code = ?
           AND v.geographic_level = 'city_municipality' AND v.mapping_status = 'reviewed'
         LIMIT 1"
    );
    $cityStmt->execute([$datasetId, $cityCode]);
    $city = $cityStmt->fetch(PDO::FETCH_ASSOC);
    if (!$city) errorResponse('Choose an active, reviewed city or municipality from the current PSGC dataset.', 422, ['errors' => ['locality_code' => 'This locality is not active.']]);

    $expectedRegionCode = null;
    $expectedProvinceCode = null;
    if ($city['parent_level'] === 'province' && $city['grandparent_level'] === 'region') {
        $expectedProvinceCode = (string) $city['parent_code'];
        $expectedRegionCode = (string) $city['grandparent_code'];
    } elseif ($city['parent_level'] === 'region') {
        $expectedRegionCode = (string) $city['parent_code'];
    } elseif ($city['parent_level'] === 'special_area') {
        // The Phase 1 importer stores the PSA's two structural group rows at
        // the root; their two-digit PSGC region slot is still authoritative.
        $expectedRegionCode = substr((string) $city['parent_code'], 0, 2) . '00000000';
        $regionCheck = $db->prepare(
            "SELECT COUNT(*) FROM locality_versions v
             INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
             WHERE v.dataset_version_id = ? AND v.psgc_code = ?
               AND v.geographic_level = 'region' AND v.mapping_status = 'reviewed'"
        );
        $regionCheck->execute([$datasetId, $expectedRegionCode]);
        if ((int) $regionCheck->fetchColumn() !== 1) $expectedRegionCode = null;
    }
    if ($expectedRegionCode === null || $expectedRegionCode !== $regionCode || $provinceCode !== ($expectedProvinceCode ?? '')) {
        errorResponse('The selected city or municipality does not belong to the selected region and province.', 422, ['errors' => ['locality_code' => 'Choose a city under the selected region and province.']]);
    }

    $barangayEntityId = null;
    if ($barangayCode !== '') {
        $barangayStmt = $db->prepare(
            "SELECT v.id, v.entity_id FROM locality_versions v
             INNER JOIN locality_entities e ON e.id = v.entity_id AND e.status = 'active'
             WHERE v.dataset_version_id = ? AND v.psgc_code = ?
               AND v.geographic_level = 'barangay' AND v.mapping_status = 'reviewed'
             LIMIT 1"
        );
        $barangayStmt->execute([$datasetId, $barangayCode]);
        $barangay = $barangayStmt->fetch(PDO::FETCH_ASSOC);
        if (!$barangay) errorResponse('Choose an active, reviewed barangay from the current PSGC dataset.', 422, ['errors' => ['barangay_code' => 'This barangay is not active.']]);
        $hierarchy = $db->prepare(
            "WITH RECURSIVE ancestors AS (
               SELECT id, entity_id, geographic_level, parent_version_id, dataset_version_id
               FROM locality_versions WHERE id = ? AND dataset_version_id = ?
               UNION ALL
               SELECT parent.id, parent.entity_id, parent.geographic_level, parent.parent_version_id, parent.dataset_version_id
               FROM locality_versions parent
               INNER JOIN ancestors child ON child.parent_version_id = parent.id AND child.dataset_version_id = parent.dataset_version_id
             )
             SELECT COUNT(*) FROM ancestors WHERE entity_id = ? AND geographic_level = 'city_municipality'"
        );
        $hierarchy->execute([(int) $barangay['id'], $datasetId, (int) $city['entity_id']]);
        if ((int) $hierarchy->fetchColumn() !== 1) {
            errorResponse('The selected barangay does not belong to the selected city or municipality.', 422, ['errors' => ['barangay_code' => 'Choose a barangay within the selected locality.']]);
        }
        $barangayEntityId = (int) $barangay['entity_id'];
    }

    return ['locality_entity_id' => (int) $city['entity_id'], 'barangay_entity_id' => $barangayEntityId];
}

function fulfillmentPsgcCode(mixed $value, string $label): string {
    if (!is_string($value) || !preg_match('/^[0-9]{10}$/D', $value)) errorResponse("Choose a valid {$label}.", 422);
    return $value;
}

/** A location is valid only while its full stored locality hierarchy is reviewed in the active edition. */
function fulfillmentLocationHasActiveLocality(PDO $db, array $location): bool {
    $cityEntityId = filter_var($location['locality_entity_id'] ?? null, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
    if ($cityEntityId === false) return false;

    $datasetId = $db->query(
        "SELECT id FROM psgc_dataset_versions
         WHERE status = 'active' AND approved_at IS NOT NULL AND activated_at IS NOT NULL
         LIMIT 1 LOCK IN SHARE MODE"
    )->fetchColumn();
    if ($datasetId === false) return false;
    $datasetId = (int) $datasetId;

    $city = $db->prepare(
        "SELECT v.id, v.parent_version_id, parent.psgc_code AS parent_code,
                parent.geographic_level AS parent_level, parent.parent_version_id AS parent_parent_version_id,
                parent.mapping_status AS parent_mapping_status,
                parent_entity.status AS parent_entity_status,
                parent_entity.geographic_level AS parent_entity_level,
                grandparent.psgc_code AS grandparent_code,
                grandparent.geographic_level AS grandparent_level,
                grandparent.parent_version_id AS grandparent_parent_version_id,
                grandparent.mapping_status AS grandparent_mapping_status,
                grandparent_entity.status AS grandparent_entity_status,
                grandparent_entity.geographic_level AS grandparent_entity_level
         FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id
         LEFT JOIN locality_versions parent
           ON parent.id = v.parent_version_id AND parent.dataset_version_id = v.dataset_version_id
         LEFT JOIN locality_entities parent_entity ON parent_entity.id = parent.entity_id
         LEFT JOIN locality_versions grandparent
           ON grandparent.id = parent.parent_version_id AND grandparent.dataset_version_id = parent.dataset_version_id
         LEFT JOIN locality_entities grandparent_entity ON grandparent_entity.id = grandparent.entity_id
         WHERE v.dataset_version_id = ? AND v.entity_id = ?
           AND v.geographic_level = 'city_municipality' AND e.geographic_level = 'city_municipality'
           AND e.status = 'active' AND v.mapping_status = 'reviewed'
         LIMIT 1"
    );
    $city->execute([$datasetId, (int) $cityEntityId]);
    $cityVersion = $city->fetch(PDO::FETCH_ASSOC);
    if (!$cityVersion || $cityVersion['parent_version_id'] === null) return false;

    $parentIsActiveReviewed = static fn(array $row, string $prefix, string $expectedLevel): bool =>
        ($row[$prefix . '_level'] ?? null) === $expectedLevel
        && ($row[$prefix . '_mapping_status'] ?? null) === 'reviewed'
        && ($row[$prefix . '_entity_status'] ?? null) === 'active'
        && ($row[$prefix . '_entity_level'] ?? null) === $expectedLevel;

    $cityParentLevel = (string) ($cityVersion['parent_level'] ?? '');
    if ($cityParentLevel === 'region') {
        if (!$parentIsActiveReviewed($cityVersion, 'parent', 'region')
            || $cityVersion['parent_parent_version_id'] !== null) {
            return false;
        }
    } elseif ($cityParentLevel === 'province') {
        if (!$parentIsActiveReviewed($cityVersion, 'parent', 'province')
            || !$parentIsActiveReviewed($cityVersion, 'grandparent', 'region')
            || $cityVersion['grandparent_parent_version_id'] !== null) {
            return false;
        }
    } elseif ($cityParentLevel === 'special_area') {
        if (!$parentIsActiveReviewed($cityVersion, 'parent', 'special_area')
            || $cityVersion['parent_parent_version_id'] !== null) {
            return false;
        }
        $regionCode = substr((string) $cityVersion['parent_code'], 0, 2) . '00000000';
        $region = $db->prepare(
            "SELECT COUNT(*) FROM locality_versions v
             INNER JOIN locality_entities e ON e.id = v.entity_id
             WHERE v.dataset_version_id = ? AND v.psgc_code = ?
               AND v.geographic_level = 'region' AND v.parent_version_id IS NULL
               AND v.mapping_status = 'reviewed' AND e.geographic_level = 'region' AND e.status = 'active'"
        );
        $region->execute([$datasetId, $regionCode]);
        if ((int) $region->fetchColumn() !== 1) return false;
    } else {
        return false;
    }

    $barangayEntityId = $location['barangay_entity_id'] ?? null;
    if ($barangayEntityId === null) return true;
    $barangayEntityId = filter_var($barangayEntityId, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
    if ($barangayEntityId === false) return false;

    $barangay = $db->prepare(
        "SELECT v.id FROM locality_versions v
         INNER JOIN locality_entities e ON e.id = v.entity_id
         WHERE v.dataset_version_id = ? AND v.entity_id = ? AND v.geographic_level = 'barangay'
           AND v.mapping_status = 'reviewed' AND e.geographic_level = 'barangay' AND e.status = 'active'
         LIMIT 1"
    );
    $barangay->execute([$datasetId, (int) $barangayEntityId]);
    $barangayVersionId = $barangay->fetchColumn();
    if ($barangayVersionId === false) return false;

    $ancestor = $db->prepare(
        "WITH RECURSIVE ancestors AS (
           SELECT id, entity_id, geographic_level, parent_version_id, dataset_version_id, mapping_status, 1 AS depth
           FROM locality_versions WHERE id = ? AND dataset_version_id = ?
           UNION ALL
           SELECT parent.id, parent.entity_id, parent.geographic_level, parent.parent_version_id,
                  parent.dataset_version_id, parent.mapping_status, child.depth + 1
           FROM locality_versions parent
           INNER JOIN ancestors child ON child.parent_version_id = parent.id AND child.dataset_version_id = parent.dataset_version_id
           WHERE child.depth < 5
         )
         SELECT a.id, a.entity_id, a.geographic_level, a.parent_version_id, a.mapping_status,
                e.geographic_level AS entity_level, e.status AS entity_status
         FROM ancestors a
         LEFT JOIN locality_entities e ON e.id = a.entity_id
         ORDER BY a.depth"
    );
    $ancestor->execute([(int) $barangayVersionId, $datasetId]);
    $versions = $ancestor->fetchAll(PDO::FETCH_ASSOC);
    if (!$versions || (int) $versions[0]['id'] !== (int) $barangayVersionId) return false;

    foreach ($versions as $index => $version) {
        if ($version['mapping_status'] !== 'reviewed'
            || $version['entity_status'] !== 'active'
            || $version['entity_level'] !== $version['geographic_level']) {
            return false;
        }
        if ((int) $version['id'] === (int) $cityVersion['id']) {
            return (int) $version['entity_id'] === (int) $cityEntityId
                && $version['geographic_level'] === 'city_municipality';
        }

        $parentId = $version['parent_version_id'];
        if ($parentId === null || !isset($versions[$index + 1])
            || (int) $versions[$index + 1]['id'] !== (int) $parentId) {
            return false;
        }
        $parentLevel = $versions[$index + 1]['geographic_level'];
        $allowedParents = match ($version['geographic_level']) {
            'barangay' => ['city_municipality', 'sub_municipality'],
            'sub_municipality' => ['city_municipality'],
            'city_municipality' => ['region', 'province', 'special_area'],
            'province' => ['region'],
            default => [],
        };
        if (!in_array($parentLevel, $allowedParents, true)) return false;
    }
    return false;
}

/** Require an active, correctly owned location whose PSGC hierarchy is still current. */
function listingHasActiveOwnedFulfillmentLocation(PDO $db, int $listingId, string $source, ?int $sellerId): bool {
    $stmt = $db->prepare(
        "SELECT fl.locality_entity_id, fl.barangay_entity_id FROM book_listings b
         INNER JOIN fulfillment_locations fl ON fl.id = b.fulfillment_location_id
         WHERE b.id = ? AND b.`format` = 'Physical' AND fl.status = 'active'
           AND ((? = 'seller' AND fl.owner_type = 'seller' AND fl.seller_id = ?)
             OR (? = 'bookify' AND fl.owner_type = 'bookify' AND fl.seller_id IS NULL))
         LIMIT 1 FOR UPDATE"
    );
    $stmt->execute([$listingId, $source, $sellerId, $source]);
    $location = $stmt->fetch(PDO::FETCH_ASSOC);
    return $location !== false && fulfillmentLocationHasActiveLocality($db, $location);
}

/** Existing unassigned listings may remain draftable; new/submit physical listings need a valid active owner location. */
function resolveListingFulfillmentLocation(
    PDO $db,
    string $ownerType,
    ?int $sellerId,
    string $format,
    mixed $requestedId,
    ?int $currentLocationId,
    string $intent,
    bool $isNew
): ?int {
    if ($format === 'E-book') return null;
    if ($format !== 'Physical') errorResponse('Choose a valid listing format.', 422);

    $rawId = is_string($requestedId) || is_int($requestedId) ? trim((string) $requestedId) : '';
    if ($rawId === '') {
        if (!$isNew && $currentLocationId === null && $intent === 'draft') return null;
        errorResponse('Select an active fulfillment location for this physical listing.', 422, ['errors' => ['fulfillment_location_id' => 'A pickup location is required.']]);
    }
    $id = filter_var($rawId, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
    if ($id === false) errorResponse('Select a valid fulfillment location.', 422, ['errors' => ['fulfillment_location_id' => 'Choose one of your available locations.']]);

    $sql = "SELECT id, locality_entity_id, barangay_entity_id FROM fulfillment_locations WHERE id = ? AND owner_type = ?";
    $params = [(int) $id, $ownerType];
    if ($ownerType === 'seller') {
        $sql .= ' AND seller_id = ?';
        $params[] = $sellerId;
    } else {
        $sql .= ' AND seller_id IS NULL';
    }
    $sql .= " AND status = 'active' LIMIT 1 FOR UPDATE";
    $stmt = $db->prepare($sql);
    $stmt->execute($params);
    $location = $stmt->fetch(PDO::FETCH_ASSOC);
    if ($location && fulfillmentLocationHasActiveLocality($db, $location)) return (int) $id;

    // Preserve a legacy assignment on an ordinary draft edit if its location
    // became inactive; it cannot be newly selected or submitted for review.
    if (!$isNew && $intent === 'draft' && $currentLocationId !== null && (int) $id === $currentLocationId) {
        $legacySql = "SELECT id FROM fulfillment_locations WHERE id = ? AND owner_type = ?";
        $legacyParams = [$currentLocationId, $ownerType];
        if ($ownerType === 'seller') { $legacySql .= ' AND seller_id = ?'; $legacyParams[] = $sellerId; }
        else $legacySql .= ' AND seller_id IS NULL';
        $legacySql .= ' LIMIT 1 FOR UPDATE';
        $legacy = $db->prepare($legacySql);
        $legacy->execute($legacyParams);
        if ($legacy->fetchColumn() !== false) return $currentLocationId;
    }
    errorResponse('The selected fulfillment location is inactive, has a locality outside the active reviewed edition, or does not belong to this listing owner.', 422, ['errors' => ['fulfillment_location_id' => 'Choose an active location owned by the correct account with a current reviewed locality.']]);
}
