"""
database.py - SQLite database helper for the Price Tracker backend.

Uses Python's built-in sqlite3 module so no external database server is needed.
All data is stored in a single local file (default: prices.db).
"""

from contextlib import contextmanager
import os
from pathlib import Path
import sqlite3
from typing import Any, Optional
import uuid

# Resolve the database path relative to this backend folder so `prices.db`
# always stays inside `/backend` regardless of where you run uvicorn from.
BASE_DIR = Path(__file__).resolve().parent
DB_NAME = os.getenv("DATABASE_PATH", "prices.db")
DB_PATH = Path(DB_NAME) if Path(DB_NAME).is_absolute() else BASE_DIR / DB_NAME


@contextmanager
def get_db():
    """
    Opens a SQLite connection, yields it for queries, commits on success,
    and closes it automatically when the `with` block finishes.
    """
    conn = sqlite3.connect(DB_PATH)
    # Row factory lets us access columns by name (e.g., row["title"]) like a dict.
    conn.row_factory = sqlite3.Row
    # IMPORTANT: SQLite disables foreign keys by default on every connection.
    # Turning this ON ensures `ON DELETE CASCADE` works properly.
    conn.execute("PRAGMA foreign_keys = ON;")
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def _ensure_column(
    conn: sqlite3.Connection, table_name: str, column_name: str, column_def: str
) -> None:
    """Safely adds a missing column to an existing SQLite table."""
    cols = {
        row["name"]
        for row in conn.execute(f"PRAGMA table_info({table_name})").fetchall()
    }
    if column_name not in cols:
        conn.execute(
            f"ALTER TABLE {table_name} ADD COLUMN {column_name} {column_def};"
        )


def init_db() -> None:
    """
    Creates the `users`, `tracked_products`, and `price_history` tables
    on server startup if they do not exist yet, and migrates new columns.
    """
    with get_db() as conn:
        conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS users (
                id TEXT PRIMARY KEY,
                email TEXT UNIQUE NOT NULL,
                password_hash TEXT NOT NULL,
                full_name TEXT,
                is_guest INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
            );

            CREATE TABLE IF NOT EXISTS tracked_products (
                id TEXT PRIMARY KEY,
                user_id TEXT NOT NULL,
                product_url TEXT NOT NULL,
                canonical_url TEXT,
                asin TEXT,
                store TEXT NOT NULL DEFAULT 'other',
                title TEXT NOT NULL,
                image_url TEXT,
                currency TEXT NOT NULL DEFAULT 'INR',
                current_price REAL NOT NULL CHECK (current_price >= 0),
                lowest_price REAL NOT NULL CHECK (lowest_price >= 0),
                highest_price REAL NOT NULL CHECK (highest_price >= 0),
                target_price REAL CHECK (target_price IS NULL OR target_price >= 0),
                last_checked_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
                UNIQUE (user_id, product_url)
            );

            CREATE INDEX IF NOT EXISTS idx_tracked_products_user_id
                ON tracked_products(user_id);

            CREATE TABLE IF NOT EXISTS price_history (
                id TEXT PRIMARY KEY,
                product_id TEXT NOT NULL,
                price REAL NOT NULL CHECK (price >= 0),
                recorded_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (product_id) REFERENCES tracked_products(id) ON DELETE CASCADE
            );

            CREATE INDEX IF NOT EXISTS idx_price_history_product_recorded
                ON price_history(product_id, recorded_at ASC);
            """
        )
        # Upgrade existing prices.db files created before ASIN/canonical_url existed
        _ensure_column(conn, "tracked_products", "canonical_url", "TEXT")
        _ensure_column(conn, "tracked_products", "asin", "TEXT")
        conn.execute(
            """
            CREATE INDEX IF NOT EXISTS idx_tracked_products_user_asin
                ON tracked_products(user_id, asin);
            """
        )
        conn.execute(
            """
            CREATE INDEX IF NOT EXISTS idx_tracked_products_user_canonical
                ON tracked_products(user_id, canonical_url);
            """
        )


# ---------------------------------------------------------------------------
# User Helpers
# ---------------------------------------------------------------------------

def get_user_by_email(email: str) -> Optional[dict[str, Any]]:
    with get_db() as conn:
        row = conn.execute(
            "SELECT * FROM users WHERE email = ?", (email.lower().strip(),)
        ).fetchone()
        return dict(row) if row else None


def get_user_by_id(user_id: str) -> Optional[dict[str, Any]]:
    with get_db() as conn:
        row = conn.execute(
            "SELECT * FROM users WHERE id = ?", (user_id,)
        ).fetchone()
        return dict(row) if row else None


def create_user(
    email: str,
    password_hash: str,
    full_name: Optional[str] = None,
    is_guest: bool = False,
) -> dict[str, Any]:
    user_id = str(uuid.uuid4())
    clean_email = email.lower().strip()
    with get_db() as conn:
        conn.execute(
            """
            INSERT INTO users (id, email, password_hash, full_name, is_guest)
            VALUES (?, ?, ?, ?, ?)
            """,
            (user_id, clean_email, password_hash, full_name, 1 if is_guest else 0),
        )
        row = conn.execute(
            "SELECT * FROM users WHERE id = ?", (user_id,)
        ).fetchone()
        return dict(row)


# ---------------------------------------------------------------------------
# Product & Price History Helpers
# ---------------------------------------------------------------------------

def get_tracked_product_by_id(product_id: str) -> Optional[dict[str, Any]]:
    with get_db() as conn:
        row = conn.execute(
            "SELECT * FROM tracked_products WHERE id = ?", (product_id,)
        ).fetchone()
        return dict(row) if row else None


def get_tracked_product_by_user_and_url(
    user_id: str,
    product_url: str,
    canonical_url: Optional[str] = None,
    asin: Optional[str] = None,
) -> Optional[dict[str, Any]]:
    with get_db() as conn:
        if asin:
            row = conn.execute(
                """
                SELECT * FROM tracked_products
                WHERE user_id = ? AND (product_url = ? OR canonical_url = ? OR asin = ?)
                LIMIT 1
                """,
                (user_id, product_url, canonical_url or product_url, asin),
            ).fetchone()
        else:
            row = conn.execute(
                """
                SELECT * FROM tracked_products
                WHERE user_id = ? AND (product_url = ? OR canonical_url = ?)
                LIMIT 1
                """,
                (user_id, product_url, canonical_url or product_url),
            ).fetchone()
        return dict(row) if row else None


def update_target_price(product_id: str, target_price: Optional[float]) -> dict[str, Any]:
    with get_db() as conn:
        conn.execute(
            "UPDATE tracked_products SET target_price = ? WHERE id = ?",
            (target_price, product_id),
        )
        row = conn.execute(
            "SELECT * FROM tracked_products WHERE id = ?", (product_id,)
        ).fetchone()
        return dict(row)


def append_price_snapshot(
    product_id: str,
    price: float,
    recorded_at: str,
    title: Optional[str] = None,
    image_url: Optional[str] = None,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    """Appends a new live price snapshot and updates product min/max/current stats."""
    rounded_price = round(price, 2)
    with get_db() as conn:
        existing = conn.execute(
            "SELECT * FROM tracked_products WHERE id = ?", (product_id,)
        ).fetchone()
        if not existing:
            raise ValueError(f"Product {product_id} not found")

        new_low = round(min(existing["lowest_price"], rounded_price), 2)
        new_high = round(max(existing["highest_price"], rounded_price), 2)

        conn.execute(
            """
            INSERT INTO price_history (id, product_id, price, recorded_at)
            VALUES (?, ?, ?, ?)
            """,
            (str(uuid.uuid4()), product_id, rounded_price, recorded_at),
        )
        conn.execute(
            """
            UPDATE tracked_products
            SET current_price = ?,
                lowest_price = ?,
                highest_price = ?,
                last_checked_at = ?,
                title = COALESCE(?, title),
                image_url = COALESCE(?, image_url)
            WHERE id = ?
            """,
            (
                rounded_price,
                new_low,
                new_high,
                recorded_at,
                title,
                image_url,
                product_id,
            ),
        )

        product_row = conn.execute(
            "SELECT * FROM tracked_products WHERE id = ?", (product_id,)
        ).fetchone()
        history_result = conn.execute(
            """
            SELECT id, price, recorded_at
            FROM price_history
            WHERE product_id = ?
            ORDER BY recorded_at ASC
            """,
            (product_id,),
        ).fetchall()
        return dict(product_row), [dict(r) for r in history_result]


def save_tracked_product_with_history(
    user_id: str,
    product_url: str,
    store: str,
    title: str,
    image_url: Optional[str],
    currency: str,
    current_price: float,
    target_price: Optional[float],
    history_points: list[tuple[float, str]],
    canonical_url: Optional[str] = None,
    asin: Optional[str] = None,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    """
    Inserts a new tracked product and its initial real price snapshot(s)
    inside a single SQLite transaction.
    """
    product_id = str(uuid.uuid4())
    all_prices = [price for price, _ in history_points] + [current_price]
    lowest_price = round(min(all_prices), 2)
    highest_price = round(max(all_prices), 2)
    resolved_canonical = canonical_url or product_url
    checked_at = history_points[-1][1] if history_points else None

    with get_db() as conn:
        conn.execute(
            """
            INSERT INTO tracked_products (
                id, user_id, product_url, canonical_url, asin, store, title, image_url,
                currency, current_price, lowest_price, highest_price, target_price,
                last_checked_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, strftime('%Y-%m-%dT%H:%M:%SZ', 'now')))
            """,
            (
                product_id,
                user_id,
                product_url,
                resolved_canonical,
                asin,
                store,
                title,
                image_url,
                currency,
                round(current_price, 2),
                lowest_price,
                highest_price,
                round(target_price, 2) if target_price is not None else None,
                checked_at,
            ),
        )

        # Insert only the real price snapshot(s)
        history_rows = [
            (str(uuid.uuid4()), product_id, round(price, 2), recorded_at)
            for price, recorded_at in history_points
        ]
        conn.executemany(
            """
            INSERT INTO price_history (id, product_id, price, recorded_at)
            VALUES (?, ?, ?, ?)
            """,
            history_rows,
        )

        product_row = conn.execute(
            "SELECT * FROM tracked_products WHERE id = ?", (product_id,)
        ).fetchone()
        history_result = conn.execute(
            """
            SELECT id, price, recorded_at
            FROM price_history
            WHERE product_id = ?
            ORDER BY recorded_at ASC
            """,
            (product_id,),
        ).fetchall()

        return dict(product_row), [dict(r) for r in history_result]


def get_price_history(product_id: str) -> list[dict[str, Any]]:
    with get_db() as conn:
        rows = conn.execute(
            """
            SELECT id, price, recorded_at
            FROM price_history
            WHERE product_id = ?
            ORDER BY recorded_at ASC
            """,
            (product_id,),
        ).fetchall()
        return [dict(r) for r in rows]


def delete_tracked_product(product_id: str, user_id: str) -> bool:
    """Deletes a tracked product belonging to `user_id` (cascades to price_history)."""
    with get_db() as conn:
        cursor = conn.execute(
            "DELETE FROM tracked_products WHERE id = ? AND user_id = ?",
            (product_id, user_id),
        )
        return cursor.rowcount > 0


def get_products_with_history_for_user(user_id: str) -> list[dict[str, Any]]:
    """
    Fetches all tracked products for a user along with each product's price history.
    """
    with get_db() as conn:
        products = conn.execute(
            """
            SELECT * FROM tracked_products
            WHERE user_id = ?
            ORDER BY created_at DESC
            """,
            (user_id,),
        ).fetchall()

        results: list[dict[str, Any]] = []
        for product in products:
            history = conn.execute(
                """
                SELECT id, price, recorded_at
                FROM price_history
                WHERE product_id = ?
                ORDER BY recorded_at ASC
                """,
                (product["id"],),
            ).fetchall()

            results.append(
                {
                    "product": dict(product),
                    "history": [dict(h) for h in history],
                }
            )
        return results
