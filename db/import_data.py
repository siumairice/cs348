"""Load the full Rebrickable dataset from data/*.csv into MySQL.

Every CSV maps to one table in db/schema.sql. DATA_DIR picks the dataset:
data/ for the full download, or data/subset/ for the small sample.

The import is skipped when every table already has the same row count as its
CSV, so restarting Compose is fast and switching DATA_DIR reloads. Set
FORCE_IMPORT=1 to drop the catalogue tables and load them again anyway.
The users, user_parts, and user_completed_sets tables are never dropped.
inventory_requirements and inventory_totals are rebuilt after every load
(and built on a skipped run if they are empty).
"""

import csv
import os
import re
import sys
import time
from pathlib import Path

from mysql.connector import Error

sys.path.append(str(Path(__file__).resolve().parent.parent))

from database import connect_with_retry

DATA_DIR = Path(os.getenv("DATA_DIR", "data"))
SCHEMA_PATH = Path(__file__).resolve().parent / "schema.sql"
BATCH_SIZE = 5000
FORCE_IMPORT = os.getenv("FORCE_IMPORT", "").lower() in ("1", "true", "yes")


def text(value):
    value = value.strip()
    return value or None


def integer(value):
    value = value.strip()
    return int(value) if value else None


def boolean(value):
    return value.strip().lower() in ("true", "t", "1")


# (table, csv file, [(column, csv field, converter)]), parent tables first.
TABLES = [
    ("themes", "themes.csv", [
        ("id", "id", integer),
        ("name", "name", str),
        ("parent_id", "parent_id", integer),
    ]),
    ("sets", "sets.csv", [
        ("set_num", "set_num", str),
        ("name", "name", str),
        ("year", "year", integer),
        ("theme_id", "theme_id", integer),
        ("num_parts", "num_parts", integer),
        ("img_url", "img_url", text),
    ]),
    ("colors", "colors.csv", [
        ("id", "id", integer),
        ("name", "name", str),
        ("rgb", "rgb", str),
        ("is_trans", "is_trans", boolean),
        ("num_parts", "num_parts", integer),
        ("num_sets", "num_sets", integer),
        ("y1", "y1", integer),
        ("y2", "y2", integer),
    ]),
    ("part_categories", "part_categories.csv", [
        ("id", "id", integer),
        ("name", "name", str),
    ]),
    ("parts", "parts.csv", [
        ("part_num", "part_num", str),
        ("name", "name", str),
        ("part_cat_id", "part_cat_id", integer),
        ("part_material", "part_material", text),
    ]),
    ("part_relationships", "part_relationships.csv", [
        ("rel_type", "rel_type", str),
        ("child_part_num", "child_part_num", str),
        ("parent_part_num", "parent_part_num", str),
    ]),
    ("elements", "elements.csv", [
        ("element_id", "element_id", str),
        ("part_num", "part_num", str),
        ("color_id", "color_id", integer),
        ("design_id", "design_id", text),
    ]),
    ("minifigs", "minifigs.csv", [
        ("fig_num", "fig_num", str),
        ("name", "name", str),
        ("num_parts", "num_parts", integer),
        ("img_url", "img_url", text),
    ]),
    ("inventories", "inventories.csv", [
        ("id", "id", integer),
        ("version", "version", integer),
        ("set_num", "set_num", str),
    ]),
    ("inventory_parts", "inventory_parts.csv", [
        ("inventory_id", "inventory_id", integer),
        ("part_num", "part_num", str),
        ("color_id", "color_id", integer),
        ("quantity", "quantity", integer),
        ("is_spare", "is_spare", boolean),
        ("img_url", "img_url", text),
    ]),
    ("inventory_sets", "inventory_sets.csv", [
        ("inventory_id", "inventory_id", integer),
        ("set_num", "set_num", str),
        ("quantity", "quantity", integer),
    ]),
    ("inventory_minifigs", "inventory_minifigs.csv", [
        ("inventory_id", "inventory_id", integer),
        ("fig_num", "fig_num", str),
        ("quantity", "quantity", integer),
    ]),
    ("color_mappings", "color_mappings.csv", [
        ("color_id", "id", integer),
        ("ext_system", "ext_system", str),
        ("ext_id", "ext_id", str),
        ("ext_descr", "ext_descr", text),
        ("is_export_id", "is_export_id", boolean),
        ("is_import_id", "is_import_id", boolean),
    ]),
    ("part_mappings", "part_mappings.csv", [
        ("part_num", "part_num", str),
        ("ext_system", "ext_system", str),
        ("ext_id", "ext_id", str),
        ("is_export_id", "is_export_id", boolean),
        ("is_import_id", "is_import_id", boolean),
    ]),
    ("set_mappings", "set_mappings.csv", [
        ("set_num", "set_num", str),
        ("ext_system", "ext_system", str),
        ("ext_id", "ext_id", str),
    ]),
]


def check_data_files():
    missing = [name for _, name, _ in TABLES if not (DATA_DIR / name).is_file()]
    if missing:
        raise SystemExit(f"Missing data files in {DATA_DIR}: {', '.join(missing)}")
    for _, filename, columns in TABLES:
        path = DATA_DIR / filename
        with path.open(newline="", encoding="utf-8") as handle:
            header = next(csv.reader(handle), [])
        # inventory_parts.csv is stored with Git LFS. Without `git lfs pull`
        # the checkout holds a small pointer file instead of the CSV.
        if header and header[0].startswith("version https://git-lfs"):
            raise SystemExit(f"{path} is a Git LFS pointer. Run `git lfs pull` first.")
        expected = [field for _, field, _ in columns]
        if header != expected:
            raise SystemExit(f"Unexpected columns in {path}: {header}; expected {expected}")


def csv_row_count(path):
    with path.open(newline="", encoding="utf-8") as handle:
        return sum(1 for _ in csv.reader(handle)) - 1


def already_loaded(cursor):
    for table, filename, _ in TABLES:
        cursor.execute(
            "SELECT COUNT(*) FROM information_schema.tables "
            "WHERE table_schema = DATABASE() AND table_name = %s",
            (table,),
        )
        if cursor.fetchone()[0] == 0:
            return False
        cursor.execute(f"SELECT COUNT(*) FROM {table}")
        if cursor.fetchone()[0] != csv_row_count(DATA_DIR / filename):
            return False
    return True


# Tables computed from the CSV tables rather than loaded from a CSV,
# children first so they can be dropped in this order.
DERIVED_TABLES = ["inventory_totals", "inventory_requirements"]


# CHECK constraints on tables the importer never drops. CREATE TABLE IF NOT
# EXISTS skips tables that already exist, so older volumes get these here.
USER_TABLE_CHECKS = [
    ("user_parts", "chk_user_parts_quantity", "quantity > 0"),
]


def run_schema(cursor):
    """Run db/schema.sql. Every statement is idempotent (IF NOT EXISTS / INSERT IGNORE)."""
    schema = re.sub(r"--[^\n]*", "", SCHEMA_PATH.read_text())
    for statement in schema.split(";"):
        sql = statement.strip()
        if sql:
            cursor.execute(sql)
    for table, name, condition in USER_TABLE_CHECKS:
        cursor.execute(
            "SELECT COUNT(*) FROM information_schema.table_constraints "
            "WHERE table_schema = DATABASE() AND table_name = %s AND constraint_name = %s",
            (table, name),
        )
        if cursor.fetchone()[0] == 0:
            cursor.execute(f"ALTER TABLE {table} ADD CONSTRAINT {name} CHECK ({condition})")
            print(f"Added {name} to {table}")


def load_schema(cursor):
    cursor.execute("SET FOREIGN_KEY_CHECKS = 0")
    for table in DERIVED_TABLES + [table for table, _, _ in reversed(TABLES)]:
        cursor.execute(f"DROP TABLE IF EXISTS {table}")
    cursor.execute("SET FOREIGN_KEY_CHECKS = 1")
    run_schema(cursor)


def derived_tables_built(cursor):
    for table in DERIVED_TABLES:
        cursor.execute(f"SELECT EXISTS (SELECT 1 FROM {table})")
        if not cursor.fetchone()[0]:
            return False
    return True


def build_derived_tables(cursor):
    """Rebuild inventory_requirements and inventory_totals from the catalogue."""
    started = time.monotonic()
    cursor.execute("TRUNCATE TABLE inventory_totals")
    cursor.execute("TRUNCATE TABLE inventory_requirements")
    # A set's own non-spare parts, plus the non-spare parts of each minifig it
    # contains (from the minifig's latest inventory, times the minifig quantity).
    # A part/colour that appears in both is summed into one lot.
    cursor.execute(
        """
        INSERT INTO inventory_requirements (inventory_id, part_num, color_id, quantity)
        SELECT inventory_id, part_num, color_id, SUM(quantity)
        FROM (
            SELECT ip.inventory_id, ip.part_num, ip.color_id, ip.quantity
            FROM inventory_parts AS ip
            WHERE ip.is_spare = 0
            UNION ALL
            SELECT im.inventory_id, fp.part_num, fp.color_id, im.quantity * fp.quantity
            FROM inventory_minifigs AS im
            JOIN inventories AS fi
              ON fi.set_num = im.fig_num
             AND fi.version = (
                 SELECT MAX(fi2.version) FROM inventories AS fi2 WHERE fi2.set_num = im.fig_num
             )
            JOIN inventory_parts AS fp ON fp.inventory_id = fi.id AND fp.is_spare = 0
        ) AS needed
        GROUP BY inventory_id, part_num, color_id
        """
    )
    print(
        f"Built {cursor.rowcount:>9,} rows in inventory_requirements "
        f"({time.monotonic() - started:.1f}s)"
    )
    started = time.monotonic()
    cursor.execute(
        """
        INSERT INTO inventory_totals (inventory_id, lots, pieces)
        SELECT inventory_id, COUNT(*), SUM(quantity)
        FROM inventory_requirements
        GROUP BY inventory_id
        """
    )
    print(
        f"Built {cursor.rowcount:>9,} rows in inventory_totals "
        f"({time.monotonic() - started:.1f}s)"
    )


def read_rows(path, columns):
    with path.open(newline="", encoding="utf-8") as handle:
        for row in csv.DictReader(handle):
            yield tuple(convert(row[field]) for _, field, convert in columns)


def import_table(cursor, table, filename, columns):
    names = ", ".join(column for column, _, _ in columns)
    placeholders = ", ".join(["%s"] * len(columns))
    sql = f"INSERT INTO {table} ({names}) VALUES ({placeholders})"

    started = time.monotonic()
    count = 0
    batch = []
    for row in read_rows(DATA_DIR / filename, columns):
        batch.append(row)
        if len(batch) >= BATCH_SIZE:
            cursor.executemany(sql, batch)
            count += len(batch)
            batch.clear()
    if batch:
        cursor.executemany(sql, batch)
        count += len(batch)
    print(f"Imported {count:>9,} rows into {table} ({time.monotonic() - started:.1f}s)")


def main():
    check_data_files()
    connection = None
    cursor = None
    try:
        connection = connect_with_retry()
        cursor = connection.cursor()

        if not FORCE_IMPORT and already_loaded(cursor):
            # Older volumes may predate newer tables, so apply the schema and
            # build the derived tables if they are empty.
            run_schema(cursor)
            if not derived_tables_built(cursor):
                build_derived_tables(cursor)
            connection.commit()
            print(f"Data from {DATA_DIR} already loaded. Set FORCE_IMPORT=1 to reload.")
            return

        load_schema(cursor)
        for table, filename, columns in TABLES:
            # A theme can list a parent that appears later in themes.csv.
            self_referencing = table == "themes"
            if self_referencing:
                cursor.execute("SET FOREIGN_KEY_CHECKS = 0")
            import_table(cursor, table, filename, columns)
            if self_referencing:
                cursor.execute("SET FOREIGN_KEY_CHECKS = 1")
        build_derived_tables(cursor)
        connection.commit()
        print(f"Rebrickable data import from {DATA_DIR} complete.")
    except Error as exc:
        print(f"Database Error: {exc}")
        sys.exit(1)
    finally:
        if cursor is not None:
            cursor.close()
        if connection is not None and connection.is_connected():
            connection.close()


if __name__ == "__main__":
    main()
