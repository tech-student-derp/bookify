#!/usr/bin/env python3
"""Validate and stage a PSA PSGC .xlsx file without activating it.

Uses only the Python standard library. Database writes are delegated to the
prepared-statement PHP CLI importer in backend/scripts/import_psgc.php.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import zipfile
import xml.etree.ElementTree as ET
from datetime import datetime
from pathlib import Path, PurePosixPath
from typing import Any

MAIN_NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
REL_NS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
PKG_REL_NS = "http://schemas.openxmlformats.org/package/2006/relationships"
NS = {"m": MAIN_NS, "r": REL_NS}
PSA_SOURCE_PAGE = "https://psa.gov.ph/classification/psgc"
LEVELS = {
    "Reg": "region",
    "Prov": "province",
    "City": "city_municipality",
    "Mun": "city_municipality",
    "SubMun": "sub_municipality",
    "Bgy": "barangay",
}
LEVEL_ORDER = {
    "region": 0,
    "special_area": 1,
    "province": 1,
    "city_municipality": 2,
    "sub_municipality": 3,
    "barangay": 4,
}


class ImportValidationError(ValueError):
    pass


def _column(cell_ref: str) -> str:
    match = re.match(r"[A-Z]+", cell_ref)
    return match.group(0) if match else ""


def _cell_value(cell: ET.Element, shared_strings: list[str]) -> str:
    value = cell.find("m:v", NS)
    if cell.attrib.get("t") == "s" and value is not None and value.text:
        index = int(value.text)
        if index < 0 or index >= len(shared_strings):
            raise ImportValidationError("Workbook has an invalid shared-string reference.")
        return shared_strings[index]
    if cell.attrib.get("t") == "inlineStr":
        return "".join(node.text or "" for node in cell.findall(".//m:t", NS))
    return value.text if value is not None and value.text else ""


def _shared_strings(book: zipfile.ZipFile) -> list[str]:
    if "xl/sharedStrings.xml" not in book.namelist():
        return []
    strings: list[str] = []
    try:
        for _, node in ET.iterparse(book.open("xl/sharedStrings.xml"), events=("end",)):
            if node.tag == f"{{{MAIN_NS}}}si":
                strings.append("".join(part.text or "" for part in node.findall(".//m:t", NS)))
                node.clear()
    except ET.ParseError as exc:
        raise ImportValidationError(f"Could not parse shared strings: {exc}") from exc
    return strings


def _sheet_paths(book: zipfile.ZipFile) -> dict[str, str]:
    try:
        workbook = ET.fromstring(book.read("xl/workbook.xml"))
        relationships = ET.fromstring(book.read("xl/_rels/workbook.xml.rels"))
    except (KeyError, ET.ParseError) as exc:
        raise ImportValidationError("File is not a readable Excel workbook.") from exc
    targets = {
        item.attrib["Id"]: item.attrib["Target"]
        for item in relationships.findall(f"{{{PKG_REL_NS}}}Relationship")
    }
    output: dict[str, str] = {}
    for sheet in workbook.findall("m:sheets/m:sheet", NS):
        relation_id = sheet.attrib.get(f"{{{REL_NS}}}id", "")
        target = targets.get(relation_id)
        if not target:
            continue
        target_path = PurePosixPath("xl") / PurePosixPath(target)
        # Workbook relationship targets may start with /xl/ or be relative to xl/.
        normalized = PurePosixPath(target.lstrip("/")) if target.startswith("/") else target_path
        output[sheet.attrib.get("name", "")] = str(normalized)
    return output


def _read_sheet_rows(book: zipfile.ZipFile, path: str, shared: list[str]):
    try:
        stream = book.open(path)
    except KeyError as exc:
        raise ImportValidationError(f"Workbook worksheet is missing: {path}") from exc
    try:
        for _, row in ET.iterparse(stream, events=("end",)):
            if row.tag != f"{{{MAIN_NS}}}row":
                continue
            values: dict[str, str] = {}
            for cell in row.findall("m:c", NS):
                values[_column(cell.attrib.get("r", ""))] = _cell_value(cell, shared)
            yield values
            row.clear()
    except ET.ParseError as exc:
        raise ImportValidationError(f"Could not parse worksheet {path}: {exc}") from exc
    finally:
        stream.close()


def _publication_date(book: zipfile.ZipFile, sheets: dict[str, str], shared: list[str]) -> str:
    metadata_path = sheets.get("Metadata")
    if not metadata_path:
        raise ImportValidationError("PSA workbook is missing its Metadata worksheet.")
    for row in _read_sheet_rows(book, metadata_path, shared):
        if row.get("A", "").strip().casefold() == "publication date:":
            raw = row.get("B", "").strip()
            try:
                return datetime.strptime(raw, "%d %B %Y").date().isoformat()
            except ValueError as exc:
                raise ImportValidationError(f"Unrecognized PSA publication date: {raw!r}") from exc
    raise ImportValidationError("PSA workbook metadata has no publication date.")


def _expected_parent(record: dict[str, Any], by_code: dict[str, dict[str, Any]]) -> str | None:
    code, level = record["code"], record["level"]
    if level == "region":
        return None
    if level == "province":
        return code[:2] + "00000000"
    if level == "city_municipality":
        province_or_area = code[:5] + "00000"
        parent = by_code.get(province_or_area)
        if province_or_area != code and parent and parent["level"] in ("province", "special_area"):
            return province_or_area
        return code[:2] + "00000000"
    if level == "sub_municipality":
        return code[:5] + "00000"
    if level == "barangay":
        return code[:7] + "000"
    return None


def validate_records(records: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Validate PSGC codes, uniqueness and hierarchy; return parent-first rows."""
    by_code: dict[str, dict[str, Any]] = {}
    for record in records:
        code = str(record.get("code", ""))
        name = str(record.get("name", "")).strip()
        level = str(record.get("level", ""))
        if not re.fullmatch(r"[0-9]{10}", code, flags=re.ASCII):
            raise ImportValidationError(f"Invalid 10-digit PSGC code: {code!r}")
        if not name:
            raise ImportValidationError(f"PSGC {code} has an empty name.")
        if level not in LEVEL_ORDER:
            raise ImportValidationError(f"PSGC {code} has an unsupported geographic level: {level!r}")
        code_shape = {
            "region": code[2:] == "0" * 8,
            "province": code[5:] == "0" * 5,
            "special_area": code[5:] == "0" * 5,
            "city_municipality": code[7:] == "000",
            "sub_municipality": code[7:] == "000",
            "barangay": True,
        }[level]
        if not code_shape:
            raise ImportValidationError(f"PSGC code {code} is inconsistent with level {level!r}.")
        if code in by_code:
            raise ImportValidationError(f"Duplicate PSGC code: {code}")
        by_code[code] = {"code": code, "name": name, "level": level}

    rows = list(by_code.values())
    # Blank-level PSA structural rows are accepted only when code hierarchy
    # identifies them as the parent of an otherwise valid city/municipality.
    referenced_specials: set[str] = set()
    for record in rows:
        if record["level"] != "city_municipality":
            continue
        candidate = record["code"][:5] + "00000"
        if candidate != record["code"] and candidate in by_code and by_code[candidate]["level"] == "special_area":
            referenced_specials.add(candidate)
    unresolved = [row["code"] for row in rows if row["level"] == "special_area" and row["code"] not in referenced_specials]
    if unresolved:
        raise ImportValidationError("Unrecognized blank-level PSGC rows are not parents of city/municipality records: " + ", ".join(unresolved))

    for record in rows:
        parent_code = _expected_parent(record, by_code)
        record["parent_code"] = parent_code
        if parent_code is None:
            if record["level"] not in ("region", "special_area"):
                raise ImportValidationError(f"PSGC {record['code']} has no derivable parent.")
            continue
        parent = by_code.get(parent_code)
        if not parent:
            raise ImportValidationError(f"PSGC {record['code']} references missing parent {parent_code}.")
        valid_parent_levels = {
            "province": {"region"},
            "city_municipality": {"region", "province", "special_area"},
            "sub_municipality": {"city_municipality"},
            "barangay": {"city_municipality", "sub_municipality"},
        }[record["level"]]
        if parent["level"] not in valid_parent_levels:
            raise ImportValidationError(
                f"PSGC {record['code']} ({record['level']}) cannot be a child of "
                f"{parent_code} ({parent['level']})."
            )
    rows.sort(key=lambda row: (LEVEL_ORDER[row["level"]], row["code"]))
    return rows


def parse_workbook(filename: Path) -> tuple[list[dict[str, Any]], str]:
    try:
        with zipfile.ZipFile(filename) as book:
            shared = _shared_strings(book)
            sheets = _sheet_paths(book)
            psgc_path = sheets.get("PSGC")
            if not psgc_path:
                raise ImportValidationError("PSA workbook is missing the PSGC worksheet.")
            publication_date = _publication_date(book, sheets, shared)
            sheet_rows = iter(_read_sheet_rows(book, psgc_path, shared))
            header = next(sheet_rows, None)
            if not header or header.get("B", "").strip() != "10-digit PSGC" or header.get("C", "").strip() != "Name" or header.get("E", "").strip() != "Geographic Level":
                raise ImportValidationError("PSGC worksheet headers do not match the inspected PSA publication format (B: 10-digit PSGC, C: Name, E: Geographic Level).")
            records: list[dict[str, Any]] = []
            for row in sheet_rows:
                code = row.get("B", "").strip()
                name = row.get("C", "").strip()
                raw_level = row.get("E", "").strip()
                if not code and not name and not raw_level:
                    continue
                # PSA appends an explanatory footnote below the tabular rows
                # in column B only; it is not a coded locality record.
                if code and not name and not raw_level:
                    continue
                # The source has two official structural grouping rows with a
                # code/name but no level; their code-derived child relationship
                # is validated before they become special_area nodes.
                level = LEVELS.get(raw_level, "special_area" if not raw_level else "")
                records.append({"code": code, "name": name, "level": level})
            return validate_records(records), publication_date
    except zipfile.BadZipFile as exc:
        raise ImportValidationError("Input is not a valid .xlsx workbook.") from exc


def main() -> int:
    parser = argparse.ArgumentParser(description="Validate and stage an official PSA PSGC workbook. This never activates a dataset.")
    parser.add_argument("workbook", type=Path)
    parser.add_argument("--edition-code", required=True, help="Unique edition label, e.g. 2026-3Q")
    parser.add_argument("--release-name", required=True, help="Human-readable PSA edition name")
    parser.add_argument("--as-of-date", help="Optional YYYY-MM-DD date stated by the official publication; never inferred from locality names")
    parser.add_argument("--admin-id", type=int, required=True, help="Existing active admin user ID recorded as importer")
    parser.add_argument("--source-url", default=PSA_SOURCE_PAGE, help="Official source page or direct PSA download URL")
    parser.add_argument("--php", dest="php_binary", default=shutil.which("php") or r"C:\xampp\php\php.exe")
    parser.add_argument("--database", help="Optional DB name override for disposable testing only")
    args = parser.parse_args()
    if not args.workbook.is_file():
        parser.error(f"Workbook does not exist: {args.workbook}")
    if not re.fullmatch(r"[A-Za-z0-9._-]{1,40}", args.edition_code):
        parser.error("--edition-code must use 1-40 letters, digits, dots, underscores, or hyphens")
    if args.admin_id <= 0:
        parser.error("--admin-id must be a positive user ID")
    if args.as_of_date:
        try:
            datetime.strptime(args.as_of_date, "%Y-%m-%d")
        except ValueError:
            parser.error("--as-of-date must be a valid YYYY-MM-DD date")

    try:
        rows, release_date = parse_workbook(args.workbook)
        source_sha256 = hashlib.sha256(args.workbook.read_bytes()).hexdigest()
        request = {
            "edition_code": args.edition_code,
            "release_name": args.release_name,
            "release_date": release_date,
            "as_of_date": args.as_of_date,
            "source_url": args.source_url,
            "source_filename": args.workbook.name,
            "source_sha256": source_sha256,
            "admin_id": args.admin_id,
            "record_count": len(rows),
            "level_counts": {level: sum(row["level"] == level for row in rows) for level in LEVEL_ORDER},
            "rows": rows,
        }
        script = Path(__file__).resolve().parents[1] / "backend" / "scripts" / "import_psgc.php"
        command = [args.php_binary, str(script)]
        if args.database:
            if not re.fullmatch(r"[A-Za-z0-9_$-]+", args.database):
                parser.error("--database contains unsafe characters")
            command.append(f"--database={args.database}")
        completed = subprocess.run(command, input=json.dumps(request, ensure_ascii=False, separators=(",", ":")).encode("utf-8"), capture_output=True)
        if completed.stdout:
            sys.stdout.buffer.write(completed.stdout)
            if not completed.stdout.endswith(b"\n"):
                sys.stdout.write("\n")
        if completed.returncode:
            if completed.stderr:
                sys.stderr.buffer.write(completed.stderr)
            return completed.returncode
        print(f"Validated {len(rows):,} PSGC rows; source SHA-256 {source_sha256}. This command does not change dataset approval or activation state.")
        return 0
    except (ImportValidationError, OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"PSGC import failed: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
