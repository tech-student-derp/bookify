<?php
/** Private management API for seller and Bookify-owned pickup locations. */
declare(strict_types=1);

ob_start();
require_once __DIR__ . '/../config/env.php';
require_once __DIR__ . '/../utils/response.php';
require_once __DIR__ . '/../config/session.php';
require_once __DIR__ . '/../config/database.php';
require_once __DIR__ . '/../utils/csrf.php';
require_once __DIR__ . '/../utils/audit.php';
require_once __DIR__ . '/../utils/fulfillment_locations.php';
require_once __DIR__ . '/../middleware/auth.php';

set_exception_handler(static function (Throwable $error): void {
    error_log('Fulfillment location API error: ' . $error->getMessage());
    errorResponse('Fulfillment location request could not be completed.', 500);
});

$action = is_string($_GET['action'] ?? null) ? $_GET['action'] : 'seller-list';
$getActions = ['seller-list', 'seller-active', 'seller-options', 'seller-primary', 'bookify-active', 'bookify-manage'];
$sellerWrites = ['seller-create', 'seller-update', 'seller-status', 'seller-primary-set'];
$bookifyWrites = ['bookify-create', 'bookify-update', 'bookify-status'];
if (!in_array($action, [...$getActions, ...$sellerWrites, ...$bookifyWrites], true)) errorResponse('Unknown fulfillment location action.', 404);
requireMethod(in_array($action, $getActions, true) ? 'GET' : 'POST');
requireAuth();
$db = getDB();

if (in_array($action, ['seller-list', 'seller-active', 'seller-options', 'seller-primary', ...$sellerWrites], true)) {
    requireDatabaseRole($db, 'seller');
    $sellerId = (int) $_SESSION['user_id'];
    requireEligibleFulfillmentSeller($db, $sellerId);
    $ownerType = 'seller';
    $ownerId = $sellerId;
} elseif ($action === 'bookify-active') {
    requireDatabaseRole($db, 'admin', 'staff');
    $ownerType = 'bookify';
    $ownerId = null;
} else {
    requireDatabaseRole($db, 'admin');
    $ownerType = 'bookify';
    $ownerId = null;
}

requireFulfillmentLocationSchema($db);
if (in_array($action, [...$sellerWrites, ...$bookifyWrites], true) && !validateCsrfToken()) {
    errorResponse('Invalid or missing CSRF token.', 403);
}

if ($action === 'seller-list') listFulfillmentLocations($db, 'seller', $ownerId, false, true);
if ($action === 'seller-active') listFulfillmentLocations($db, 'seller', $ownerId, true, false);
if ($action === 'seller-options') listFulfillmentLocations($db, 'seller', $ownerId, false, false);
if ($action === 'seller-primary') getSellerPrimaryLocation($db, $ownerId);
if ($action === 'seller-primary-set') setSellerPrimaryLocation($db, $ownerId, getJsonBody());
if ($action === 'bookify-active') listFulfillmentLocations($db, 'bookify', null, true, false);
if ($action === 'bookify-manage') listFulfillmentLocations($db, 'bookify', null, false, true);
if (str_ends_with($action, '-create')) saveFulfillmentLocation($db, $ownerType, $ownerId, null);
if (str_ends_with($action, '-update')) {
    $body = getJsonBody();
    $id = fulfillmentLocationId($body['id'] ?? null);
    saveFulfillmentLocation($db, $ownerType, $ownerId, $id, $body);
}
if (str_ends_with($action, '-status')) updateFulfillmentLocationStatus($db, $ownerType, $ownerId, getJsonBody());

function listFulfillmentLocations(PDO $db, string $ownerType, ?int $ownerId, bool $activeOnly, bool $privateFields): never {
    $where = 'fl.owner_type = ?';
    $params = [$ownerType];
    if ($ownerType === 'seller') { $where .= ' AND fl.seller_id = ?'; $params[] = $ownerId; }
    else $where .= ' AND fl.seller_id IS NULL';
    if ($activeOnly) $where .= " AND fl.status = 'active'";

    $activeDataset = $db->query("SELECT id FROM psgc_dataset_versions WHERE status = 'active' LIMIT 1")->fetchColumn();
    $dataSql = "
      SELECT fl.id, fl.owner_type, fl.seller_id, fl.label, fl.street_address,
             fl.locality_entity_id, fl.barangay_entity_id, fl.postal_code,
             fl.pickup_contact_name, fl.pickup_contact_number, fl.status, fl.created_at, fl.updated_at,
             lv.psgc_code AS locality_code, lv.name AS locality_name,
             lv.geographic_level AS locality_level, parent.psgc_code AS parent_code,
             parent.name AS parent_name, parent.geographic_level AS parent_level,
             grandparent.psgc_code AS grandparent_code, grandparent.name AS grandparent_name,
             grandparent.geographic_level AS grandparent_level,
             CASE
               WHEN parent.geographic_level = 'region' THEN parent.psgc_code
               WHEN parent.geographic_level = 'province' THEN grandparent.psgc_code
               WHEN parent.geographic_level = 'special_area' THEN CONCAT(LEFT(parent.psgc_code, 2), '00000000')
               ELSE NULL
             END AS region_code,
             CASE WHEN parent.geographic_level = 'province' THEN parent.psgc_code ELSE NULL END AS province_code,
             CASE WHEN parent.geographic_level = 'special_area' THEN parent.psgc_code ELSE NULL END AS special_area_code,
             bv.psgc_code AS barangay_code, bv.name AS barangay_name
      FROM fulfillment_locations fl
      LEFT JOIN locality_versions lv ON lv.id = (
        SELECT v.id FROM locality_versions v
        INNER JOIN psgc_dataset_versions d ON d.id = v.dataset_version_id
        WHERE v.entity_id = fl.locality_entity_id AND v.mapping_status = 'reviewed'
          AND d.status IN ('active','retired')
        ORDER BY (d.status = 'active') DESC, d.id DESC LIMIT 1
      )
      LEFT JOIN locality_versions parent ON parent.id = lv.parent_version_id
      LEFT JOIN locality_versions grandparent ON grandparent.id = parent.parent_version_id
      LEFT JOIN locality_versions bv ON bv.id = (
        SELECT v.id FROM locality_versions v
        INNER JOIN psgc_dataset_versions d ON d.id = v.dataset_version_id
        WHERE v.entity_id = fl.barangay_entity_id AND v.mapping_status = 'reviewed'
          AND d.status IN ('active','retired')
        ORDER BY (d.status = 'active') DESC, d.id DESC LIMIT 1
      )
      WHERE {$where}
      ORDER BY fl.status = 'active' DESC, fl.label, fl.id";
    $stmt = $db->prepare($dataSql);
    $stmt->execute($params);
    $locations = $stmt->fetchAll(PDO::FETCH_ASSOC);
    foreach ($locations as &$location) {
        $location['locality_is_active'] = fulfillmentLocationHasActiveLocality($db, $location);
    }
    unset($location);
    if ($activeOnly) {
        $locations = array_values(array_filter($locations, static fn(array $location): bool => $location['locality_is_active']));
    }
    if (!$locations) successResponse(['locations' => [], 'locality_dataset_active' => $activeDataset !== false]);

    $byLocation = [];
    if ($privateFields) {
        $ids = array_map(static fn(array $location): int => (int) $location['id'], $locations);
        $marks = implode(',', array_fill(0, count($ids), '?'));
        $listingsStmt = $db->prepare(
            "SELECT id, fulfillment_location_id, title, format, listing_status, publication_status, availability, archived_at
             FROM book_listings WHERE fulfillment_location_id IN ({$marks}) ORDER BY title, id"
        );
        $listingsStmt->execute($ids);
        foreach ($listingsStmt->fetchAll(PDO::FETCH_ASSOC) as $listing) {
            $listing['id'] = (int) $listing['id'];
            $listing['is_active'] = $listing['format'] === 'Physical'
                && $listing['listing_status'] === 'approved'
                && $listing['publication_status'] === 'published'
                && $listing['availability'] === 'available'
                && $listing['archived_at'] === null;
            $byLocation[(int) $listing['fulfillment_location_id']][] = $listing;
        }
    }

    foreach ($locations as &$location) {
        $id = (int) $location['id'];
        $dependent = $byLocation[$id] ?? [];
        $location['id'] = $id;
        $location['locality_entity_id'] = (int) $location['locality_entity_id'];
        $location['barangay_entity_id'] = $location['barangay_entity_id'] === null ? null : (int) $location['barangay_entity_id'];
        if ($privateFields) {
            $location['listing_count'] = count($dependent);
            $location['active_listing_count'] = count(array_filter($dependent, static fn(array $listing): bool => $listing['is_active']));
            $location['listings'] = array_map(static fn(array $listing): array => [
                'id' => $listing['id'], 'title' => $listing['title'], 'format' => $listing['format'],
                'listing_status' => $listing['listing_status'], 'publication_status' => $listing['publication_status'],
                'availability' => $listing['availability'], 'is_active' => $listing['is_active'],
            ], $dependent);
        }
        $location['locality_label'] = implode(', ', array_filter([
            $location['barangay_name'] ?: null,
            $location['locality_name'] ?: 'PSGC locality unavailable',
            $location['parent_level'] === 'province' ? $location['parent_name'] : null,
            $location['grandparent_level'] === 'region' ? $location['grandparent_name'] : ($location['parent_level'] === 'region' ? $location['parent_name'] : null),
        ]));
        foreach (['seller_id','created_at','updated_at','parent_code','parent_name','parent_level','grandparent_code','grandparent_name','grandparent_level'] as $key) unset($location[$key]);
        if (!$privateFields) {
            foreach ([
                'street_address','pickup_contact_name','pickup_contact_number','postal_code','seller_id',
                'locality_entity_id','barangay_entity_id','locality_code','locality_name','locality_level',
                'region_code','province_code','special_area_code','barangay_code','barangay_name',
                'listings','listing_count','active_listing_count',
            ] as $key) unset($location[$key]);
        }
    }
    unset($location);
    successResponse(['locations' => $locations, 'locality_dataset_active' => $activeDataset !== false]);
}

function saveFulfillmentLocation(PDO $db, string $ownerType, ?int $ownerId, ?int $id, ?array $body = null): never {
    $body ??= getJsonBody();
    $label = locationText($body['label'] ?? null, 'label', 120);
    $streetAddress = locationText($body['street_address'] ?? null, 'street address', 255);
    $contactName = locationText($body['pickup_contact_name'] ?? null, 'pickup contact name', 160);
    $contactNumber = locationText($body['pickup_contact_number'] ?? null, 'pickup contact number', 20);
    if (!preg_match('/^(?:\+?63|0)9\d{9}$/D', $contactNumber)) {
        errorResponse('Enter a valid Philippine mobile number, such as 09171234567.', 422, ['errors' => ['pickup_contact_number' => 'Use a valid Philippine mobile number.']]);
    }
    $postalCodeRaw = $body['postal_code'] ?? '';
    if (!is_string($postalCodeRaw)) errorResponse('Enter a valid postal code.', 422);
    $postalCode = trim($postalCodeRaw);
    if ($postalCode !== '' && !preg_match('/^[0-9]{4}$/D', $postalCode)) {
        errorResponse('Enter a four-digit Philippine postal code.', 422, ['errors' => ['postal_code' => 'Use four digits.']]);
    }

    $db->beginTransaction();
    try {
        if ($id !== null) lockOwnedLocation($db, $id, $ownerType, $ownerId);
        $locality = resolveFulfillmentLocality($db, $body);
        if ($id === null) {
            $stmt = $db->prepare(
                'INSERT INTO fulfillment_locations
                 (owner_type, seller_id, label, street_address, locality_entity_id, barangay_entity_id,
                  postal_code, pickup_contact_name, pickup_contact_number, status)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, \'active\')'
            );
            $stmt->execute([$ownerType, $ownerId, $label, $streetAddress, $locality['locality_entity_id'], $locality['barangay_entity_id'], $postalCode !== '' ? $postalCode : null, $contactName, $contactNumber]);
            $id = (int) $db->lastInsertId();
            $event = 'fulfillment_location.create';
        } else {
            $stmt = $db->prepare(
                'UPDATE fulfillment_locations SET label = ?, street_address = ?, locality_entity_id = ?, barangay_entity_id = ?,
                    postal_code = ?, pickup_contact_name = ?, pickup_contact_number = ?
                 WHERE id = ? AND owner_type = ?' . ($ownerType === 'seller' ? ' AND seller_id = ?' : ' AND seller_id IS NULL')
            );
            $params = [$label, $streetAddress, $locality['locality_entity_id'], $locality['barangay_entity_id'], $postalCode !== '' ? $postalCode : null, $contactName, $contactNumber, $id, $ownerType];
            if ($ownerType === 'seller') $params[] = $ownerId;
            $stmt->execute($params);
            $event = 'fulfillment_location.update';
        }
        recordAdminAudit($db, (int) $_SESSION['user_id'], $event, 'fulfillment_location', $id, ['owner_type' => $ownerType]);
        $db->commit();
    } catch (Throwable $error) {
        if ($db->inTransaction()) $db->rollBack();
        throw $error;
    }
    successResponse(['message' => $event === 'fulfillment_location.create' ? 'Fulfillment location created.' : 'Fulfillment location saved.', 'location_id' => $id], $event === 'fulfillment_location.create' ? 201 : 200);
}

function updateFulfillmentLocationStatus(PDO $db, string $ownerType, ?int $ownerId, array $body): never {
    $id = fulfillmentLocationId($body['id'] ?? null);
    $status = $body['status'] ?? null;
    if (!is_string($status) || !in_array($status, ['active','inactive'], true)) errorResponse('Choose active or inactive status.', 422);
    $db->beginTransaction();
    try {
        $location = lockOwnedLocation($db, $id, $ownerType, $ownerId);
        if ($status === 'active' && $location['status'] !== 'active' && !fulfillmentLocationHasActiveLocality($db, $location)) {
            $db->rollBack();
            errorResponse('This location cannot be activated because its locality is not part of the active reviewed PSGC dataset. Edit and save it with a current locality first.', 409, ['code' => 'location_locality_not_active']);
        }
        if ($status === 'inactive' && $location['status'] === 'active') {
            if (sellerPrimaryLocationSchemaReady($db)) {
                $primaryStmt = $db->prepare('SELECT COUNT(*) FROM seller_profiles WHERE primary_fulfillment_location_id = ?');
                $primaryStmt->execute([$id]);
                if ((int) $primaryStmt->fetchColumn() > 0) {
                    $db->rollBack();
                    errorResponse(
                        'This location is the seller storefront primary pickup location. Choose another primary location or clear the selection before deactivating it.',
                        409,
                        ['code' => 'primary_location_in_use']
                    );
                }
            }
            $dependencies = $db->prepare(
                "SELECT COUNT(*) FROM book_listings
                 WHERE fulfillment_location_id = ? AND `format` = 'Physical'
                   AND listing_status = 'approved' AND publication_status = 'published'
                   AND availability = 'available' AND archived_at IS NULL"
            );
            $dependencies->execute([$id]);
            $count = (int) $dependencies->fetchColumn();
            if ($count > 0) {
                $db->rollBack();
                errorResponse(
                    "This location cannot be deactivated because {$count} active physical listing(s) still use it. Reassign those listings or use the existing workflow to make them unavailable, unpublished, or archived first.",
                    409,
                    ['code' => 'active_listings_depend_on_location', 'active_listing_count' => $count]
                );
            }
        }
        $update = $db->prepare(
            'UPDATE fulfillment_locations SET status = ? WHERE id = ? AND owner_type = ?'
            . ($ownerType === 'seller' ? ' AND seller_id = ?' : ' AND seller_id IS NULL')
        );
        $params = [$status, $id, $ownerType];
        if ($ownerType === 'seller') $params[] = $ownerId;
        $update->execute($params);
        recordAdminAudit($db, (int) $_SESSION['user_id'], 'fulfillment_location.status', 'fulfillment_location', $id, ['status' => $status, 'owner_type' => $ownerType]);
        $db->commit();
    } catch (Throwable $error) {
        if ($db->inTransaction()) $db->rollBack();
        throw $error;
    }
    successResponse(['message' => $status === 'active' ? 'Fulfillment location activated.' : 'Fulfillment location deactivated.']);
}

function lockOwnedLocation(PDO $db, int $id, string $ownerType, ?int $ownerId): array {
    $sql = 'SELECT id, status, locality_entity_id, barangay_entity_id FROM fulfillment_locations WHERE id = ? AND owner_type = ?';
    $params = [$id, $ownerType];
    if ($ownerType === 'seller') { $sql .= ' AND seller_id = ?'; $params[] = $ownerId; }
    else $sql .= ' AND seller_id IS NULL';
    $stmt = $db->prepare($sql . ' FOR UPDATE');
    $stmt->execute($params);
    $location = $stmt->fetch(PDO::FETCH_ASSOC);
    if (!$location) errorResponse('Fulfillment location not found.', 404);
    return $location;
}

function getSellerPrimaryLocation(PDO $db, ?int $sellerId): never {
    requireSellerPrimaryLocationSchema($db);
    $stmt = $db->prepare('SELECT primary_fulfillment_location_id FROM seller_profiles WHERE user_id = ? LIMIT 1');
    $stmt->execute([$sellerId]);
    $primaryId = $stmt->fetchColumn();
    successResponse([
        'has_profile' => $primaryId !== false || sellerProfileExists($db, $sellerId),
        'primary_location_id' => $primaryId === false || $primaryId === null ? null : (int) $primaryId,
    ]);
}

function setSellerPrimaryLocation(PDO $db, ?int $sellerId, array $body): never {
    requireSellerPrimaryLocationSchema($db);
    $rawId = $body['primary_location_id'] ?? null;
    $locationId = null;
    if ($rawId !== null && $rawId !== '') {
        $locationId = filter_var($rawId, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
        if ($locationId === false) errorResponse('Choose an active pickup location.', 422, ['errors' => ['primary_location_id' => 'Choose one of your active locations.']]);
        $locationId = (int) $locationId;
    }

    $db->beginTransaction();
    try {
        $profile = $db->prepare('SELECT user_id FROM seller_profiles WHERE user_id = ? FOR UPDATE');
        $profile->execute([$sellerId]);
        if (!$profile->fetchColumn()) {
            $db->rollBack();
            errorResponse('Save your store profile before selecting a primary pickup location.', 409, ['code' => 'seller_profile_required']);
        }

        if ($locationId !== null) {
            $locationStmt = $db->prepare(
                "SELECT id, locality_entity_id, barangay_entity_id FROM fulfillment_locations
                 WHERE id = ? AND owner_type = 'seller' AND seller_id = ? AND status = 'active'
                 LIMIT 1 FOR UPDATE"
            );
            $locationStmt->execute([$locationId, $sellerId]);
            $location = $locationStmt->fetch(PDO::FETCH_ASSOC);
            if (!$location || !fulfillmentLocationHasActiveLocality($db, $location)) {
                $db->rollBack();
                errorResponse('Choose an active pickup location that you own and that uses a current reviewed PSGC locality.', 422, ['code' => 'invalid_primary_location']);
            }
        }

        $update = $db->prepare('UPDATE seller_profiles SET primary_fulfillment_location_id = ?, updated_at = NOW() WHERE user_id = ?');
        $update->execute([$locationId, $sellerId]);
        recordAdminAudit($db, (int) $_SESSION['user_id'], 'seller_profile.primary_location', 'seller_profile', $sellerId, ['primary_location_id' => $locationId]);
        $db->commit();
    } catch (Throwable $error) {
        if ($db->inTransaction()) $db->rollBack();
        throw $error;
    }

    successResponse(['message' => $locationId === null ? 'Primary pickup location cleared.' : 'Primary pickup location updated.', 'primary_location_id' => $locationId]);
}

function sellerProfileExists(PDO $db, ?int $sellerId): bool {
    $stmt = $db->prepare('SELECT 1 FROM seller_profiles WHERE user_id = ? LIMIT 1');
    $stmt->execute([$sellerId]);
    return $stmt->fetchColumn() !== false;
}

function locationText(mixed $value, string $label, int $maximum): string {
    if (!is_string($value)) errorResponse("Enter a valid {$label}.", 422);
    $clean = trim(strip_tags($value));
    if ($clean === '' || mb_strlen($clean) > $maximum) {
        errorResponse(ucfirst($label) . ' is required and must be at most ' . $maximum . ' characters.', 422, ['errors' => [$label => 'This field is required.']]);
    }
    return $clean;
}

function fulfillmentLocationId(mixed $value): int {
    $id = filter_var($value, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
    if ($id === false) errorResponse('A valid fulfillment location ID is required.', 422);
    return (int) $id;
}
