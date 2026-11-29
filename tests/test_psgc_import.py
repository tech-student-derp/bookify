import unittest

from tools.import_psgc import ImportValidationError, validate_records


class PsgcValidationTests(unittest.TestCase):
    def setUp(self):
        self.valid = [
            {"code": "0100000000", "name": "Region I", "level": "region"},
            {"code": "0100100000", "name": "Province A", "level": "province"},
            {"code": "0100101000", "name": "Town A", "level": "city_municipality"},
            {"code": "0100101001", "name": "Barangay A", "level": "barangay"},
        ]

    def test_valid_parent_chain_is_derived(self):
        rows = validate_records(self.valid)
        by_code = {row["code"]: row for row in rows}
        self.assertEqual(by_code["0100100000"]["parent_code"], "0100000000")
        self.assertEqual(by_code["0100101000"]["parent_code"], "0100100000")
        self.assertEqual(by_code["0100101001"]["parent_code"], "0100101000")

    def test_rejects_invalid_code(self):
        records = [dict(row) for row in self.valid]
        records[1]["code"] = "01001X0000"
        with self.assertRaisesRegex(ImportValidationError, "Invalid 10-digit"):
            validate_records(records)

    def test_rejects_code_shape_inconsistent_with_level(self):
        records = [dict(row) for row in self.valid]
        records[0]["code"] = "0100000001"
        with self.assertRaisesRegex(ImportValidationError, "inconsistent with level"):
            validate_records(records)

    def test_rejects_duplicate_codes(self):
        records = self.valid + [dict(self.valid[-1])]
        with self.assertRaisesRegex(ImportValidationError, "Duplicate PSGC code"):
            validate_records(records)

    def test_rejects_missing_parent(self):
        with self.assertRaisesRegex(ImportValidationError, "missing parent"):
            validate_records(self.valid[1:])

    def test_rejects_incompatible_parent_level(self):
        records = [
            {"code": "0100000000", "name": "Region I", "level": "region"},
            {"code": "0100100000", "name": "Province A", "level": "province"},
            {"code": "0100101000", "name": "Invalid Sub-municipality Slot", "level": "sub_municipality"},
        ]
        with self.assertRaisesRegex(ImportValidationError, "cannot be a child"):
            validate_records(records)

    def test_accepts_only_code_derived_special_area_parent(self):
        rows = validate_records([
            {"code": "0990100000", "name": "Special grouping", "level": "special_area"},
            {"code": "0990101000", "name": "City A", "level": "city_municipality"},
        ])
        self.assertEqual(rows[1]["parent_code"], "0990100000")
        with self.assertRaisesRegex(ImportValidationError, "not parents"):
            validate_records([
                {"code": "0990100000", "name": "Unreferenced grouping", "level": "special_area"},
                {"code": "0100000000", "name": "Region I", "level": "region"},
            ])


if __name__ == "__main__":
    unittest.main()
