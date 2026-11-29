# Bookify Phase 2 — Fulfillment Locations

## Scope

Phase 2 adds seller-owned and Bookify-owned pickup locations and links new or edited physical listings to a location. It does not create shipments, change checkout, calculate delivery prices, import profile addresses, or change order history.

## Migration order

1. Apply `database/migrations/2026_11_29_phase1_psgc_locality_foundation.sql` to a reviewed environment.
2. Import the selected official PSA PSGC edition, review its locality mappings, and explicitly activate that dataset. The importer does not activate an edition automatically.
3. Apply `database/migrations/2026_11_29_phase2_fulfillment_locations.sql`.
4. Deploy the matching backend and frontend code.

The local live database inspected during implementation is MariaDB 10.4.32 and does not currently contain the Phase 1 locality tables. Neither migration was applied to it. Phase 2 depends on `locality_entities` from Phase 1 and cannot be applied first.

## Data model

`fulfillment_locations` stores an owner type, optional seller owner ID, label, private street address and pickup contact, canonical city/municipality entity ID, optional barangay entity ID, postal code, active status, and timestamps. A database check constraint allows only `(seller, non-null seller_id)` or `(bookify, null seller_id)`. Foreign keys retain sellers, locality entities, and listing references. The new nullable `book_listings.fulfillment_location_id` preserves all existing records as-is.

Locality codes are selectors only. The server resolves them against the active reviewed PSGC edition and stores Phase 1 stable entity IDs. It verifies region, province, city/municipality, and optional barangay ancestry. PSGC special-area rows are associated with a region by the official two-digit code prefix; names are not used as identifiers.

## Access and privacy

- Approved, active, verified sellers manage only their own locations. Seller IDs come from the authenticated session.
- Administrators manage Bookify locations. Staff see only active Bookify locations and can choose one while creating a Bookify physical listing.
- Customers and sellers cannot access Bookify locations; staff cannot write any Bookify location; administrators do not manage seller locations through this API.
- Location-selection responses omit street addresses, postal codes, pickup contacts, and dependent listing details. Manager views return the private fields only to the owning seller or to administrators managing Bookify locations.
- Public catalog endpoints were not changed and do not join or return fulfillment location data.
- Existing seller profile addresses are untouched and are never copied automatically.

## Listing behavior

With the Phase 2 schema installed, new physical seller listings require an active location owned by that seller. Existing unassigned physical listings remain unassigned; sellers can keep an unassigned legacy listing as a draft, but must assign a location before resubmitting it. E-books do not require a location. Bookify physical listing creation requires an active Bookify location. Approval and publication of a physical listing are blocked when it has no active location of the correct owner.

Seller and back-office listing views identify unassigned physical listings. Existing Bookify listings have no edit/reassignment screen in the current application; they remain unchanged and cannot be newly approved or published until a future supported assignment flow is provided. Already published historical/current listings are not modified by this phase.

Location deactivation is blocked while an approved, published, available, non-archived physical listing still references it. The response reports the blocking count and does not reassign listings. Reactivation also requires the stored locality and optional barangay to exist in the active reviewed edition.

## Operational notes

The location API requires an active reviewed PSGC edition before a location can be created or edited. An absent Phase 1/2 schema returns a migration-required response; legacy listing behavior remains available until Phase 2 exists. Do not apply either migration to the live database until the Phase 1 dataset has been reviewed and activated in a planned deployment.

No shipment grouping, delivery pricing, courier integration, driver assignment, checkout, COD, or historical-order changes are included.
