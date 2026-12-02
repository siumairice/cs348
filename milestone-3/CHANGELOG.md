## Sample database setup

- Expanded `db/schema.sql` to create the Rebrickable tables needed by the sample dataset, plus `users`, `user_parts`, and `user_completed_sets`.
- Updated `db/import_sample.py` to load CSVs from `data/subset/` by default, validate input files and headers, normalize boolean values, and import rows in batches.
- Configured Compose to mount `data/subset/` for the sample import, with the full `data/` mount documented as a commented alternative.
- Updated `db/test-sample.sql` with queries and demo user data matching the Indiana Jones sample rows.
- Documented database setup, sample query execution, and the distinction between subset and full-dataset output in the README.

## Similar parts (Feature 5)

- Added `GET /api/parts` to search parts by number or name. Each result includes how many related parts it has, and an exact part-number match is listed first.
- Added `GET /api/parts/{part_num}`, which returns a part and its related parts from `part_relationships` (prints, patterns, alternate moulds, alternates, sub-parts, pairs), together with the relationship type and which side of the relationship the requested part is on. Results are paginated with `limit`/`offset` and include the total and a count per relationship group.
- Added `/parts` (search) and `/parts/[partNum]` (related parts grouped by relationship) pages to the frontend, plus a Parts link in the nav. Clicking a row opens that part. The detail page shows 100 related parts per page (`?page=N`).
- Added the related-parts query for part 2339 to `db/test-sample.sql` and its subset output to `db/test-sample.out`.
- Documented the new endpoints in the README.

## Milestone 2 feedback

- **Feature 3 counts minifigure parts.** Rebrickable keeps a set's minifigures in `inventory_minifigs` and their parts in each minifig's own inventory, so `inventory_parts` alone left them out. The importer now builds `inventory_requirements`: each inventory's non-spare parts plus its minifigs' parts (latest minifig inventory version, times the minifig quantity). `inventory_totals` is built from it, and `BUILDABLE_SQL` and "I own this set" read it instead of `inventory_parts`. A set's required pieces now match its piece count, for example Rivendell needs 6,181 pieces (was 6,088) and COMCON002-1 needs 116. On the full data, owning Rivendell now makes 4 sets buildable instead of 12. The other 8 were minifigure packs that the old query called buildable because it skipped the minifigure parts.
- **Sample rows that get filtered out.** `data/subset/` now has 6 sets (all real Rebrickable rows): 7625-1 River Chase (two inventory versions), 7048-1 Troll Warship and 6074-1 Black Falcon's Fortress (Castle subthemes, part 2339 in other colours and as spares), KSB28-1 (0 pieces, empty inventory), and the inventories of COMCON002-1's two minifigures. `db/test-sample.sql` adds a second user who owns only COMCON002-1's bricks and has a completed set of their own, and notes what each query leaves out.
- **Feature 5 sample test.** The subset now has part 76768 and its alternate relationship to 2339, so the sample output matches the report's expected output. The test uses the app's query (with the category join and `FIELD` ordering), and a print relationship that doesn't involve 2339 shows the filter working.
- Re-ran `db/test-production.sql` and `db/explain_production.py` for the new Feature 3 query.
