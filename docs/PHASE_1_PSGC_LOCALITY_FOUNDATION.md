# Phase 1 — Philippine Locality Data Foundation

This phase adds versioned PSA PSGC storage, a command-line staging and review workflow, and public read-only locality lookups. It does not add locality IDs to seller profiles, listings, orders, or checkout.

## PSA workbook inspected

The importer targets the attached official `PSGC-3Q-2026-Publication-Datafile.xlsx` layout. It reads the `Metadata` and `PSGC` worksheets and checks the header cells `B1` (`10-digit PSGC`), `C1` (`Name`), and `E1` (`Geographic Level`). The workbook metadata publication date is `30 September 2026`. The `PSGC` sheet uses the levels `Reg`, `Prov`, `City`, `Mun`, `SubMun`, and `Bgy`; it also contains two blank-level coded structural parents, which the importer recognizes as `special_area` only when the code hierarchy validates them as a parent. It does not interpret names as locality identity.

The source record is PSA's [PSGC publication page](https://psa.gov.ph/classification/psgc). The importer records the actual workbook filename and SHA-256. Pass a direct PSA download URL with `--source-url` when available; otherwise it records the publication page URL.

## Migration

Review and back up the database before applying the additive migration. It is not applied to the live database by this change.

```powershell
Get-Content database/migrations/2026_11_29_phase1_psgc_locality_foundation.sql | C:\xampp\mysql\bin\mysql.exe -u root bookify
```

The migration creates:

- `psgc_dataset_versions` — PSA edition, publication dates, source URL/file/hash, importer, reviewer/approver/activator/retirement actors and timestamps, validation summary, and lifecycle status. A generated unique active slot prevents two active editions.
- `locality_entities` — stable identity independent of an edition.
- `locality_versions` — edition-specific code, name, level, parent, and reviewed identity mapping.
- `locality_continuity_reviews` — explicit reviewed rename, code change, reparent, merge, split, or retirement decisions.

## Import and review workflow

Use an existing active administrator ID. Import validates workbook structure, code format and uniqueness, recognized levels, and parent existence/level. It uses Python's standard library to read `.xlsx`; PHP PDO with prepared statements performs the database writes. No third-party package is required.

```powershell
python tools/import_psgc.py C:\path\PSGC-3Q-2026-Publication-Datafile.xlsx `
  --edition-code 2026-3Q `
  --release-name "PSGC 3Q 2026" `
  --admin-id 1 `
  --as-of-date 2026-09-30 `
  --source-url https://psa.gov.ph/classification/psgc
```

The command only creates a `staged` dataset. Reimporting the same edition and SHA-256 returns the existing dataset without duplicate rows; reusing an edition code with different bytes is rejected. It never activates a dataset.

For the first edition only, review the official baseline and explicitly map every row to a new pending entity:

```powershell
php backend/scripts/review_psgc_dataset.php --action=initial-baseline --version-id=1 --admin-id=1
php backend/scripts/review_psgc_dataset.php --action=approve --version-id=1 --admin-id=1
php backend/scripts/review_psgc_dataset.php --action=activate --version-id=1 --admin-id=1
```

For later editions, exact PSGC code **and** unchanged name, level, and parent are reused automatically. Any changed, added, or removed locality remains unresolved and blocks approval until reviewed. Examples:

```powershell
# Review a genuinely new locality as a new identity.
php backend/scripts/review_psgc_dataset.php --action=map --version-id=2 --admin-id=1 --code=1234567890 --new-entity=yes --rationale="New official PSGC entry"

# Explicitly carry an identity through an official code/name/parent change.
php backend/scripts/review_psgc_dataset.php --action=map --version-id=2 --admin-id=1 --code=1234567891 --entity-id=45 --from-code=1234567890 --relationship=code_changed --rationale="Reviewed PSA legal change record"

# Confirm a code absent from the new release was retired.
php backend/scripts/review_psgc_dataset.php --action=retire --version-id=2 --admin-id=1 --from-code=1234567890 --rationale="Confirmed retired in the PSA change record"

php backend/scripts/review_psgc_dataset.php --action=approve --version-id=2 --admin-id=1
php backend/scripts/review_psgc_dataset.php --action=activate --version-id=2 --admin-id=1
```

Use `--action=link` to record an additional same-level continuity relation after the target has been mapped. This supports merges and splits; choose one relation value per command:

```powershell
php backend/scripts/review_psgc_dataset.php --action=link --version-id=2 --admin-id=1 --code=1234567891 --from-code=1234567890 --relationship=merged_into --rationale="Reviewed PSA consolidation record"
```

The command requires an admin account and is CLI-only; there is no import/review HTTP endpoint. Never use a name match alone as continuity evidence. Record the actual official legal/change source in the rationale.

## Read-only lookup endpoints

These are public because PSGC reference data is public; only rows in the active edition with reviewed mappings and active entities are returned. Every child query validates that the parent is in the active edition and has the expected level. Requests use GET only.

- `GET /backend/controllers/LocalityController.php?action=regions`
- `GET /backend/controllers/LocalityController.php?action=provinces&parent_code=1300000000`
- `GET /backend/controllers/LocalityController.php?action=cities&parent_code=1400100000`
- `GET /backend/controllers/LocalityController.php?action=barangays&parent_code=1380100000`

The `cities` lookup accepts region, province, and official special-area parents to cover HUCs and PSA special groupings. Barangay lookup traverses sub-municipality children, if present. If the migration is absent, no dataset is active, or the parent is invalid, the endpoint returns an explicit error instead of guessing.

## Limitations

- This phase does not activate the attached workbook automatically. Review and activation are explicit administrator CLI operations.
- The 3Q 2026 workbook metadata provides a publication date but no separate effective/as-of date field; the import leaves `as_of_date` null unless the operator supplies an official date with `--as-of-date`.
- PSGC code-slot rules define hierarchy for this PSA workbook. Unsupported future sheet/header or level changes fail validation and require importer review rather than being guessed.
- Existing free-form addresses and historical snapshots are untouched and are not mapped automatically.
