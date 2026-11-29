-- Add seller storefront primary pickup selection and one account-wide avatar key.
-- Prerequisites: Phase 2 fulfillment locations and the seller_profiles table.
-- This migration does not map legacy seller profile addresses or assign listing locations.

ALTER TABLE users
  ADD COLUMN avatar_key VARCHAR(53) NULL AFTER contact_number;

ALTER TABLE seller_profiles
  ADD COLUMN primary_fulfillment_location_id BIGINT UNSIGNED NULL AFTER banner_path,
  ADD KEY idx_seller_profiles_primary_fulfillment_location (primary_fulfillment_location_id),
  ADD CONSTRAINT fk_seller_profiles_primary_fulfillment_location
    FOREIGN KEY (primary_fulfillment_location_id)
    REFERENCES fulfillment_locations (id)
    ON DELETE RESTRICT;
