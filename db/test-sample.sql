-- test-sample.sql: the feature queries run on the sample database (data/subset/).
--
-- Load the sample first, then run this script:
--   docker compose run --rm -e DATA_DIR=/data/subset importer
--   docker compose exec -T db mysql -uroot -pcs348pass --default-character-set=utf8mb4 \
--     --batch --raw lego_sets < db/test-sample.sql
--
-- Each query is the one the app runs (app.py), with its %s parameters filled in.
-- The sample has rows that each query must leave out, so the output also shows the
-- filters working:
--   * 6074-1 Black Falcon's Fortress has part 2339 only in other colours (one lot is spares).
--   * 7048-1 Troll Warship and 6074-1 are in Castle subthemes, not Indiana Jones.
--   * KSB28-1 is an Indiana Jones set with 0 pieces and an inventory with no parts.
--   * 7625-1 River Chase has two inventory versions that both contain 2339.
--   * fig-005869 and fig-005870 are the minifigures in COMCON002-1; their parts are in
--     their own inventories (58117, 58118), not in COMCON002-1's inventory.
--   * Part 3626bpr0546 is a print of 3626b, a relationship that doesn't involve 2339.

-- ---------------------------------------------------------------------------
-- Setup: two users.
--   sample_user owns every part of COMCON002-1, minifigure parts included.
--   bricks_only_user owns only COMCON002-1's own bricks, without the minifigure parts.
-- ---------------------------------------------------------------------------
INSERT INTO users (username, email)
VALUES
    ('sample_user', 'sample@example.com'),
    ('bricks_only_user', 'bricks@example.com')
ON DUPLICATE KEY UPDATE email = VALUES(email);

-- Clearing the users' data first keeps the output the same when the script is re-run.
DELETE FROM user_parts
WHERE user_id IN (SELECT id FROM users WHERE username IN ('sample_user', 'bricks_only_user'));
DELETE FROM user_completed_sets
WHERE user_id IN (SELECT id FROM users WHERE username IN ('sample_user', 'bricks_only_user'));

-- The app's "I own this set" query (POST /api/users/{id}/parts/from-set/{set_num}).
-- It adds the set's requirements from inventory_requirements, which the importer
-- builds from the set's own parts plus its minifigures' parts.
INSERT INTO user_parts (user_id, part_num, color_id, quantity)
SELECT u.id, ir.part_num, ir.color_id, ir.quantity
FROM users AS u
JOIN inventories AS i ON i.set_num = 'COMCON002-1'
JOIN inventory_requirements AS ir ON ir.inventory_id = i.id
WHERE u.username = 'sample_user'
  AND i.version = (SELECT MAX(version) FROM inventories WHERE set_num = 'COMCON002-1')
ON DUPLICATE KEY UPDATE quantity = user_parts.quantity + VALUES(quantity);

-- bricks_only_user gets only COMCON002-1's own inventory_parts (what "I own this set"
-- added before minifigure parts were counted).
INSERT INTO user_parts (user_id, part_num, color_id, quantity)
SELECT u.id, ip.part_num, ip.color_id, ip.quantity
FROM users AS u
JOIN inventories AS i ON i.set_num = 'COMCON002-1'
JOIN inventory_parts AS ip ON ip.inventory_id = i.id
WHERE u.username = 'bricks_only_user'
  AND ip.is_spare = 0;

-- "Mark as Completed" (POST /api/completed/{set_num}), with fixed dates so the
-- output is the same every run. bricks_only_user's set must not appear in
-- sample_user's list.
INSERT INTO user_completed_sets (user_id, set_num, completed_at)
SELECT id, 'COMCON002-1', '2026-10-15 10:00:00' FROM users WHERE username = 'sample_user';
INSERT INTO user_completed_sets (user_id, set_num, completed_at)
SELECT id, '20004-1', '2026-10-20 10:00:00' FROM users WHERE username = 'sample_user';
INSERT INTO user_completed_sets (user_id, set_num, completed_at)
SELECT id, '7625-1', '2026-10-25 10:00:00' FROM users WHERE username = 'bricks_only_user';

-- Query 1. What each user owns: sample_user has 7 lots (13 pieces), 4 of them from
-- the minifigures; bricks_only_user has the 3 brick lots (6 pieces).
SELECT
    u.username,
    up.part_num,
    up.color_id,
    up.quantity
FROM user_parts AS up
JOIN users AS u ON u.id = up.user_id
WHERE u.username IN ('sample_user', 'bricks_only_user')
ORDER BY u.username DESC, up.part_num, up.color_id;

-- Query 2. Feature 1 (R6): sets containing part 2339 in Dark Brown (colour 308),
-- newest first. The app's query (GET /api/parts/{part_num}/sets), first page of 48.
-- 7625-1 appears once although both of its inventory versions contain the part.
-- 6074-1 is left out: it has 2339 only in Light Gray (7) and Yellow (14).
SELECT DISTINCT
    s.set_num,
    s.name,
    s.year,
    s.num_parts,
    t.name AS theme_name,
    parent.name AS parent_theme_name
FROM
    sets AS s
    JOIN inventories AS i ON i.set_num = s.set_num
    JOIN inventory_parts AS ip ON ip.inventory_id = i.id
    LEFT JOIN themes AS t ON t.id = s.theme_id
    LEFT JOIN themes AS parent ON parent.id = t.parent_id
WHERE
    ip.part_num = '2339'
    AND ip.color_id = 308
    AND ip.is_spare = 0
ORDER BY
    s.year DESC,
    s.set_num
LIMIT 48 OFFSET 0;

-- Query 3. Feature 2 (R7): Indiana Jones sets (theme 264 and its direct subthemes)
-- with at least 10 pieces, fewest pieces first. The app's query (GET /api/sets),
-- first page of 48. KSB28-1 (0 pieces) and the two Castle sets are left out.
SELECT
    s.set_num,
    s.name,
    s.year,
    s.num_parts,
    t.name AS theme_name,
    parent.name AS parent_theme_name
FROM
    sets AS s
    LEFT JOIN themes AS t ON s.theme_id = t.id
    LEFT JOIN themes AS parent ON t.parent_id = parent.id
WHERE
    (s.theme_id = 264 OR t.parent_id = 264)
    AND s.num_parts >= 10
ORDER BY
    s.num_parts IS NULL,
    s.num_parts ASC,
    s.name
LIMIT 48 OFFSET 0;

-- Query 4. Feature 2 with a parent theme: Castle (186) includes its subthemes
-- Black Falcons and Fantasy Era. The Indiana Jones sets are left out.
SELECT
    s.set_num,
    s.name,
    s.year,
    s.num_parts,
    t.name AS theme_name,
    parent.name AS parent_theme_name
FROM
    sets AS s
    LEFT JOIN themes AS t ON s.theme_id = t.id
    LEFT JOIN themes AS parent ON t.parent_id = parent.id
WHERE
    (s.theme_id = 186 OR t.parent_id = 186)
    AND s.num_parts >= 10
ORDER BY
    s.num_parts IS NULL,
    s.num_parts ASC,
    s.name
LIMIT 48 OFFSET 0;

-- Query 5. Feature 3 (R8): sets sample_user can build, biggest first.
-- The app's query (BUILDABLE_SQL in app.py, GET /api/users/{id}/buildable); the app
-- asks for one more row than the page size of 48 to know if there is another page.
-- COMCON002-1 needs 13 pieces: 6 of its own and 7 from its two minifigures.
-- Left out: the minifigure inventories (not sets), 7625-1 and 7048-1 (the user has
-- too few of 2339), 7625-1's older version 1, and KSB28-1 (no parts at all).
WITH matched AS (
    SELECT
        ir.inventory_id,
        SUM(o.quantity >= ir.quantity) AS lots_covered,
        SUM(LEAST(ir.quantity, o.quantity)) AS pieces_owned
    FROM
        user_parts AS o
        JOIN inventory_requirements AS ir
            ON ir.part_num = o.part_num
            AND ir.color_id = o.color_id
    WHERE
        o.user_id = (SELECT id FROM users WHERE username = 'sample_user')
    GROUP BY
        ir.inventory_id
),
coverage AS (
    SELECT
        m.inventory_id,
        it.pieces AS pieces_required,
        m.pieces_owned,
        it.lots - m.lots_covered AS lots_missing
    FROM
        matched AS m
        JOIN inventory_totals AS it ON it.inventory_id = m.inventory_id
)
SELECT
    s.set_num,
    s.name,
    s.year,
    CAST(cov.pieces_required AS SIGNED) AS pieces_required,
    CAST(cov.pieces_owned AS SIGNED) AS pieces_owned,
    CAST(cov.lots_missing AS SIGNED) AS lots_missing
FROM
    coverage AS cov
    JOIN inventories AS i ON i.id = cov.inventory_id
    JOIN sets AS s ON s.set_num = i.set_num
WHERE
    i.version = (SELECT MAX(i2.version) FROM inventories AS i2 WHERE i2.set_num = i.set_num)
    AND cov.lots_missing = 0
ORDER BY
    cov.pieces_required DESC,
    s.set_num
LIMIT 49;

-- Query 6. Feature 3, "Almost there" for sample_user (the same query with
-- lots_missing > 0, limit 12). 7625-1 is listed once, for its latest version.
WITH matched AS (
    SELECT
        ir.inventory_id,
        SUM(o.quantity >= ir.quantity) AS lots_covered,
        SUM(LEAST(ir.quantity, o.quantity)) AS pieces_owned
    FROM
        user_parts AS o
        JOIN inventory_requirements AS ir
            ON ir.part_num = o.part_num
            AND ir.color_id = o.color_id
    WHERE
        o.user_id = (SELECT id FROM users WHERE username = 'sample_user')
    GROUP BY
        ir.inventory_id
),
coverage AS (
    SELECT
        m.inventory_id,
        it.pieces AS pieces_required,
        m.pieces_owned,
        it.lots - m.lots_covered AS lots_missing
    FROM
        matched AS m
        JOIN inventory_totals AS it ON it.inventory_id = m.inventory_id
)
SELECT
    s.set_num,
    s.name,
    s.year,
    CAST(cov.pieces_required AS SIGNED) AS pieces_required,
    CAST(cov.pieces_owned AS SIGNED) AS pieces_owned,
    CAST(cov.lots_missing AS SIGNED) AS lots_missing
FROM
    coverage AS cov
    JOIN inventories AS i ON i.id = cov.inventory_id
    JOIN sets AS s ON s.set_num = i.set_num
WHERE
    i.version = (SELECT MAX(i2.version) FROM inventories AS i2 WHERE i2.set_num = i.set_num)
    AND cov.lots_missing > 0
ORDER BY
    cov.pieces_owned / cov.pieces_required DESC,
    cov.lots_missing,
    s.set_num
LIMIT 12;

-- Query 7. Feature 3, "Almost there" for bricks_only_user. Without the minifigure
-- parts, COMCON002-1 is not buildable: 4 lots (7 pieces) are missing.
WITH matched AS (
    SELECT
        ir.inventory_id,
        SUM(o.quantity >= ir.quantity) AS lots_covered,
        SUM(LEAST(ir.quantity, o.quantity)) AS pieces_owned
    FROM
        user_parts AS o
        JOIN inventory_requirements AS ir
            ON ir.part_num = o.part_num
            AND ir.color_id = o.color_id
    WHERE
        o.user_id = (SELECT id FROM users WHERE username = 'bricks_only_user')
    GROUP BY
        ir.inventory_id
),
coverage AS (
    SELECT
        m.inventory_id,
        it.pieces AS pieces_required,
        m.pieces_owned,
        it.lots - m.lots_covered AS lots_missing
    FROM
        matched AS m
        JOIN inventory_totals AS it ON it.inventory_id = m.inventory_id
)
SELECT
    s.set_num,
    s.name,
    s.year,
    CAST(cov.pieces_required AS SIGNED) AS pieces_required,
    CAST(cov.pieces_owned AS SIGNED) AS pieces_owned,
    CAST(cov.lots_missing AS SIGNED) AS lots_missing
FROM
    coverage AS cov
    JOIN inventories AS i ON i.id = cov.inventory_id
    JOIN sets AS s ON s.set_num = i.set_num
WHERE
    i.version = (SELECT MAX(i2.version) FROM inventories AS i2 WHERE i2.set_num = i.set_num)
    AND cov.lots_missing > 0
ORDER BY
    cov.pieces_owned / cov.pieces_required DESC,
    cov.lots_missing,
    s.set_num
LIMIT 12;

-- Query 8. Feature 4 (R9): sample_user's completed sets, newest first
-- (GET /api/completed). bricks_only_user's 7625-1 is left out.
SELECT
    s.set_num,
    s.name,
    ucs.completed_at
FROM
    user_completed_sets AS ucs
    JOIN sets AS s ON s.set_num = ucs.set_num
WHERE
    ucs.user_id = (SELECT id FROM users WHERE username = 'sample_user')
ORDER BY
    ucs.completed_at DESC;

-- "Remove" button (DELETE /api/completed/{set_num}): the app runs
--   DELETE FROM user_completed_sets WHERE user_id = %s AND set_num = %s
DELETE FROM user_completed_sets
WHERE
    user_id = (SELECT id FROM users WHERE username = 'sample_user')
    AND set_num = '20004-1';

-- Query 9. Feature 4 again after removing 20004-1: only COMCON002-1 is left.
SELECT
    s.set_num,
    s.name,
    ucs.completed_at
FROM
    user_completed_sets AS ucs
    JOIN sets AS s ON s.set_num = ucs.set_num
WHERE
    ucs.user_id = (SELECT id FROM users WHERE username = 'sample_user')
ORDER BY
    ucs.completed_at DESC;

-- Query 10. Feature 5 (R10): parts related to part 2339. The app's query
-- (GET /api/parts/{part_num}), first page of 100. The 3626bpr0546 -> 3626b print
-- relationship is left out because it doesn't involve 2339.
SELECT
    r.rel_type,
    'child' AS role,
    p.part_num,
    p.name,
    c.name AS category_name
FROM
    part_relationships AS r
    JOIN parts AS p ON p.part_num = r.parent_part_num
    JOIN part_categories AS c ON c.id = p.part_cat_id
WHERE
    r.child_part_num = '2339'
UNION ALL
SELECT
    r.rel_type,
    'parent' AS role,
    p.part_num,
    p.name,
    c.name AS category_name
FROM
    part_relationships AS r
    JOIN parts AS p ON p.part_num = r.child_part_num
    JOIN part_categories AS c ON c.id = p.part_cat_id
WHERE
    r.parent_part_num = '2339'
ORDER BY
    FIELD(rel_type, 'P', 'T', 'M', 'A', 'B', 'R'),
    role DESC,
    part_num
LIMIT 100 OFFSET 0;
