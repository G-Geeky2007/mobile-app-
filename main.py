"""
main.py - FastAPI Backend for the Price Tracker Mobile App.

Run locally (accessible over local Wi-Fi for your Flutter device):
    uvicorn main:app --reload --host 0.0.0.0 --port 8000
"""

from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
import hashlib
import hmac
import json
import os
import random
import re
import secrets
import time
from typing import Any, Literal, Optional
from urllib.parse import parse_qs, urlencode, urljoin, urlparse, urlunparse
import uuid

from bs4 import BeautifulSoup
from dotenv import load_dotenv
from fastapi import FastAPI, Header, HTTPException, Request, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from google import genai
from pydantic import BaseModel, Field
import requests

try:
    from curl_cffi import requests as cffi_requests  # type: ignore[import-not-found]
except ImportError:
    cffi_requests = None

import database

# 1. Load environment variables from `.env` (e.g., GEMINI_API_KEY)
load_dotenv()


# 2. Lifespan hook: automatically creates SQLite tables when the server starts
@asynccontextmanager
async def lifespan(app: FastAPI):
    database.init_db()
    yield


app = FastAPI(
    title="Price Tracker API",
    description="Beginner-friendly FastAPI + SQLite + Gemini AI backend",
    version="1.0.0",
    lifespan=lifespan,
)

# 3. Enable CORS so the Flutter app can connect over local Wi-Fi or web/emulator
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)


# ===========================================================================
# Pydantic Schemas (JSON Data Contracts between Flutter and FastAPI)
# ===========================================================================

class LoginRequest(BaseModel):
    email: Optional[str] = None
    password: Optional[str] = None
    guest: bool = False
    full_name: Optional[str] = None


class LoginResponse(BaseModel):
    user_id: str
    access_token: str
    token_type: str = "bearer"
    email: str
    full_name: Optional[str] = None
    is_guest: bool
    created_at: str
    user: dict[str, Any]


class TrackProductRequest(BaseModel):
    product_url: str
    target_price: Optional[float] = Field(default=None, ge=0)
    user_id: str
    currency: Optional[str] = Field(default=None, max_length=10)


class CreateProductRequest(BaseModel):
    url: str
    target_price: Optional[float] = Field(default=None, ge=0)
    currency: Optional[str] = Field(default=None, max_length=10)


class PricePointResponse(BaseModel):
    id: str
    price: float
    recorded_at: str


class TrackedProductResponse(BaseModel):
    id: str
    user_id: str
    product_url: str
    canonical_url: Optional[str] = None
    asin: Optional[str] = None
    store: str
    title: str
    image_url: Optional[str] = None
    currency: str
    current_price: float
    lowest_price: float
    highest_price: float
    target_price: Optional[float] = None
    last_checked_at: str
    created_at: str


class TrackProductResponse(BaseModel):
    product: TrackedProductResponse
    history: list[PricePointResponse]
    scrape_mode: Literal["live", "existing"]


class ProductWithHistoryResponse(BaseModel):
    product: TrackedProductResponse
    history: list[PricePointResponse]


class UserProductsResponse(BaseModel):
    user_id: str
    items: list[ProductWithHistoryResponse]


class AiVerdictRequest(BaseModel):
    # Option A: Pass product_id and the backend fetches details + 10-day history from SQLite
    product_id: Optional[str] = None
    # Option B: Or pass product data directly from Flutter
    title: Optional[str] = None
    url: Optional[str] = None
    current_price: Optional[float] = Field(default=None, ge=0)
    target_price: Optional[float] = Field(default=None, ge=0)
    # Accepts either floats [54999.0, ...] or objects [{"date": "...", "price": 54999.0}, ...]
    price_history: Optional[list[Any]] = None
    currency: str = "INR"


class AiVerdictResponse(BaseModel):
    product_id: Optional[str] = None
    verdict: Literal["BUY_NOW", "WAIT", "WATCH", "NEUTRAL"]
    confidence: float = 0.8
    summary: str
    reasoning: list[str]
    recommendation: str
    recommended_action: str
    generated_at: str


# ===========================================================================
# Password Hashing Helpers (using Python's built-in standard library)
# ===========================================================================

def hash_password(password: str) -> str:
    """Hashes a password with a random salt using PBKDF2-SHA256."""
    salt = secrets.token_hex(16)
    digest = hashlib.pbkdf2_hmac(
        "sha256", password.encode("utf-8"), salt.encode("utf-8"), 100_000
    ).hex()
    return f"{salt}${digest}"


def verify_password(password: str, stored_hash: str) -> bool:
    """Safely compares a plain-text password against the stored `salt$digest`."""
    try:
        salt, expected_digest = stored_hash.split("$", 1)
    except ValueError:
        return False
    actual_digest = hashlib.pbkdf2_hmac(
        "sha256", password.encode("utf-8"), salt.encode("utf-8"), 100_000
    ).hex()
    return hmac.compare_digest(actual_digest, expected_digest)


# ===========================================================================
# Web Scraper + Redirect/ASIN Resolution + Anti-Bot Detection
# ===========================================================================

BROWSER_HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        "AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/131.0.0.0 Safari/537.36"
    ),
    "Accept": (
        "text/html,application/xhtml+xml,application/xml;q=0.9,"
        "image/avif,image/webp,image/apng,*/*;q=0.8"
    ),
    "Accept-Language": "en-IN,en;q=0.9",
    "Accept-Encoding": "gzip, deflate, br",
    "Cache-Control": "no-cache",
    "Pragma": "no-cache",
    "Sec-Fetch-Dest": "document",
    "Sec-Fetch-Mode": "navigate",
    "Sec-Fetch-Site": "none",
    "Sec-Fetch-User": "?1",
    "Upgrade-Insecure-Requests": "1",
}

MOBILE_BROWSER_HEADERS = {
    **BROWSER_HEADERS,
    "User-Agent": (
        "Mozilla/5.0 (Linux; Android 14; Pixel 8) "
        "AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/131.0.0.0 Mobile Safari/537.36"
    ),
}

MAX_REDIRECTS = 10
REQUEST_TIMEOUT_SECONDS = 12
ASIN_URL_PATTERN = re.compile(
    r"/(?:dp|gp/product|gp/aw/d|product)/([A-Z0-9]{10})(?:[/?#]|$)",
    re.IGNORECASE,
)
FLIPKART_KEEP_QUERY_KEYS = ("pid", "lid")


class ScraperError(Exception):
    """Structured scraping failure returned cleanly to the client."""

    def __init__(
        self,
        detail: str,
        code: str,
        status_code: int = status.HTTP_422_UNPROCESSABLE_CONTENT,
        resolved_url: Optional[str] = None,
    ):
        super().__init__(detail)
        self.detail = detail
        self.code = code
        self.status_code = status_code
        self.resolved_url = resolved_url


@app.exception_handler(ScraperError)
async def scraper_error_handler(_request: Request, exc: ScraperError):
    return JSONResponse(
        status_code=exc.status_code,
        content={
            "detail": exc.detail,
            "code": exc.code,
            "resolved_url": exc.resolved_url,
        },
    )


INDIAN_STORES = {
    "flipkart",
    "myntra",
    "croma",
    "ajio",
    "nykaa",
    "tatacliq",
    "meesho",
    "snapdeal",
}

CURRENCY_ALIASES = {
    "INR": "INR",
    "₹": "INR",
    "RS": "INR",
    "RS.": "INR",
    "USD": "USD",
    "$": "USD",
    "US$": "USD",
    "EUR": "EUR",
    "€": "EUR",
    "GBP": "GBP",
    "£": "GBP",
}


def _normalize_currency_code(raw: Optional[str]) -> Optional[str]:
    """Maps currency symbols/aliases ('₹', '$', 'inr') to uppercase ISO codes."""
    if not raw:
        return None
    cleaned = raw.strip().upper()
    if cleaned in CURRENCY_ALIASES:
        return CURRENCY_ALIASES[cleaned]
    if len(cleaned) == 3 and cleaned.isalpha():
        return cleaned
    return None


def _detect_currency_from_text(raw_text: Optional[str]) -> Optional[str]:
    """Detects currency from a scraped price string such as '₹54,999' or '$199.99'."""
    if not raw_text:
        return None
    text = raw_text.strip()
    if "₹" in text or re.search(r"\b(?:INR|Rs\.?)\b", text, re.IGNORECASE):
        return "INR"
    if "€" in text or re.search(r"\bEUR\b", text, re.IGNORECASE):
        return "EUR"
    if "£" in text or re.search(r"\bGBP\b", text, re.IGNORECASE):
        return "GBP"
    if "$" in text or re.search(r"\bUSD\b", text, re.IGNORECASE):
        return "USD"
    return None


def _detect_store(url: str) -> str:
    host = urlparse(url).netloc.lower()
    if "amazon." in host or "amzn." in host:
        return "amazon"
    for store_name in INDIAN_STORES:
        if f"{store_name}." in host:
            return store_name
    return "other"


def _guess_currency_from_url(url: str, store: str) -> str:
    """Last-resort currency fallback from domain/store when page & user omit it."""
    host = urlparse(url).netloc.lower()
    if store in INDIAN_STORES or host.endswith(".in"):
        return "INR"
    if host.endswith(".com"):
        return "USD"
    return "INR"


def _resolve_currency(
    scraped_currency: Optional[str],
    preferred_currency: Optional[str],
    url: str,
    store: str,
) -> str:
    """
    Resolves final ISO currency code using strict priority:
    1) Actual currency scraped from page metadata/symbol
    2) User-selected currency from the Flutter UI
    3) Domain-based guess
    """
    return (
        _normalize_currency_code(scraped_currency)
        or _normalize_currency_code(preferred_currency)
        or _guess_currency_from_url(url, store)
    )


def _parse_price_number(raw_text: Optional[str]) -> Optional[float]:
    """Extracts a float price from strings like '₹54,999.00' or '$199.99'."""
    if not raw_text:
        return None
    cleaned = raw_text.replace(",", "").strip()
    match = re.search(r"(\d+(?:\.\d{1,2})?)", cleaned)
    if not match:
        return None
    try:
        value = float(match.group(1))
        return value if value > 0 else None
    except ValueError:
        return None


def _iter_json_ld_nodes(data: Any):
    """Recursively yields dict nodes from JSON-LD lists and `@graph` arrays."""
    if isinstance(data, list):
        for item in data:
            yield from _iter_json_ld_nodes(item)
    elif isinstance(data, dict):
        yield data
        if "@graph" in data:
            yield from _iter_json_ld_nodes(data["@graph"])


def _is_product_json_ld(node: dict[str, Any]) -> bool:
    raw_type = node.get("@type")
    if isinstance(raw_type, list):
        return any(str(t).lower() == "product" for t in raw_type)
    if isinstance(raw_type, str):
        return raw_type.strip().lower() == "product"
    # Fallback: some sites omit @type on a direct offer-bearing dict
    return "offers" in node and "name" in node


def _extract_ld_image(raw_image: Any) -> Optional[str]:
    if isinstance(raw_image, str):
        return raw_image
    if isinstance(raw_image, list) and raw_image:
        return _extract_ld_image(raw_image[0])
    if isinstance(raw_image, dict):
        return raw_image.get("url") or raw_image.get("contentUrl")
    return None


def _extract_from_json_ld(
    soup: BeautifulSoup,
) -> tuple[Optional[str], Optional[str], Optional[float], Optional[str]]:
    """
    Layer 1: Checks all <script type="application/ld+json"> tags for `@type: Product`
    and extracts name, image, offers.price / lowPrice, and offers.priceCurrency.
    """
    best_title: Optional[str] = None
    best_image: Optional[str] = None
    best_price: Optional[float] = None
    best_currency: Optional[str] = None

    for script in soup.find_all("script", type="application/ld+json"):
        raw_json = script.string or script.get_text() or ""
        if not raw_json.strip():
            continue
        try:
            data = json.loads(raw_json)
        except (json.JSONDecodeError, TypeError):
            continue

        for item in _iter_json_ld_nodes(data):
            if not _is_product_json_ld(item):
                continue

            if not best_title and isinstance(item.get("name"), str):
                best_title = item["name"].strip()
            if not best_image:
                best_image = _extract_ld_image(item.get("image"))

            offers = item.get("offers")
            offer_list = offers if isinstance(offers, list) else [offers]
            for offer in offer_list:
                if not isinstance(offer, dict):
                    continue
                raw_val = offer.get("price") or offer.get("lowPrice")
                raw_price = str(raw_val) if raw_val is not None else ""
                price = _parse_price_number(raw_price)
                if price:
                    best_price = price
                    best_currency = _normalize_currency_code(
                        offer.get("priceCurrency")
                    ) or _detect_currency_from_text(raw_price)
                    return best_title, best_image, best_price, best_currency

    return best_title, best_image, best_price, best_currency


def _extract_asin_from_url(url: str) -> Optional[str]:
    match = ASIN_URL_PATTERN.search(url)
    return match.group(1).upper() if match else None


def _clean_flipkart_url(raw_url: str) -> str:
    """
    Normalizes a Flipkart product URL (to `/p/itm...`), stripping share/tracking
    query parameters while preserving variant identifiers (`pid`, `lid`).
    """
    parsed = urlparse(raw_url)
    host = parsed.netloc or "www.flipkart.com"
    if host.startswith(("dl.", "m.")):
        host = "www.flipkart.com"

    query_map = parse_qs(parsed.query)
    kept_pairs: list[tuple[str, str]] = []
    for key in FLIPKART_KEEP_QUERY_KEYS:
        vals = query_map.get(key)
        if vals and vals[0]:
            kept_pairs.append((key, vals[0]))

    clean_query = urlencode(kept_pairs)
    return urlunparse(("https", host, parsed.path, "", clean_query, ""))


def _extract_asin_and_canonical(
    final_url: str, soup: BeautifulSoup, store: str
) -> tuple[Optional[str], str]:
    """
    Resolves product identifier (ASIN on Amazon) and canonical URL from the
    redirected URL or HTML `<link rel="canonical">`.
    """
    asin = _extract_asin_from_url(final_url)

    canonical_tag = soup.find("link", rel="canonical")
    canonical_href = (
        canonical_tag.get("href", "").strip()
        if canonical_tag and canonical_tag.get("href")
        else None
    )
    if not asin and canonical_href:
        asin = _extract_asin_from_url(canonical_href)

    if not asin:
        asin_input = soup.find("input", id="ASIN")
        if asin_input and asin_input.get("value"):
            candidate = asin_input["value"].strip().upper()
            if re.fullmatch(r"[A-Z0-9]{10}", candidate):
                asin = candidate

    if not asin:
        dp_node = soup.select_one("[data-asin]")
        if dp_node and dp_node.get("data-asin"):
            candidate = dp_node["data-asin"].strip().upper()
            if re.fullmatch(r"[A-Z0-9]{10}", candidate):
                asin = candidate

    parsed_final = urlparse(final_url)
    if store == "amazon" and asin:
        host = parsed_final.netloc or "www.amazon.in"
        if host.startswith("amzn."):
            host = "www.amazon.in"
        return asin, f"https://{host}/dp/{asin}"

    if store == "flipkart":
        if "/p/itm" in parsed_final.path:
            return asin, _clean_flipkart_url(final_url)
        if canonical_href and canonical_href.startswith(("http://", "https://")):
            return asin, _clean_flipkart_url(canonical_href)
        return asin, _clean_flipkart_url(final_url)

    if canonical_href and canonical_href.startswith(("http://", "https://")):
        return asin, canonical_href

    return asin, final_url


def _extract_meta_refresh_url(html: str, base_url: str) -> Optional[str]:
    """Extracts redirect URL from `<meta http-equiv="refresh" content="0;url=...">`."""
    match = re.search(
        r'<meta[^>]+http-equiv=["\']?refresh["\']?[^>]+content=["\'][^"\']*url=([^"\'>\s]+)',
        html,
        re.IGNORECASE,
    )
    if not match:
        return None
    target = match.group(1).strip().strip("'\"")
    return urljoin(base_url, target) if target else None


def _create_http_session(use_mobile: bool = False):
    """Creates a curl_cffi browser-impersonated session if installed, else requests.Session."""
    headers = MOBILE_BROWSER_HEADERS if use_mobile else BROWSER_HEADERS
    if cffi_requests is not None:
        session = cffi_requests.Session(impersonate="chrome131")
        session.headers.update(headers)
        return session
    session = requests.Session()
    session.max_redirects = MAX_REDIRECTS
    session.headers.update(headers)
    return session


def _fetch_page_with_redirects(
    url: str, use_mobile: bool = False
) -> requests.Response:
    """
    Follows HTTP 301/302 redirects (e.g., amzn.in, flipkart.com/s/..., dl.flipkart.com)
    and meta-refresh redirects using a browser-impersonated Session with retry handling.
    """
    session = _create_http_session(use_mobile=use_mobile)

    last_exc: Optional[Exception] = None
    for attempt in range(2):
        try:
            response = session.get(
                url,
                timeout=REQUEST_TIMEOUT_SECONDS,
                allow_redirects=True,
            )
            # Follow a meta-refresh hop if short-link gateway returns an HTML redirect
            hops = 0
            while response.status_code < 400 and hops < 3:
                next_url = _extract_meta_refresh_url(response.text, str(response.url))
                if not next_url or next_url == str(response.url):
                    break
                response = session.get(
                    next_url,
                    timeout=REQUEST_TIMEOUT_SECONDS,
                    allow_redirects=True,
                )
                hops += 1

            if response.status_code in (429, 503, 529) and attempt == 0:
                time.sleep(0.8)
                continue
            return response
        except requests.TooManyRedirects as exc:
            raise ScraperError(
                detail="Product URL redirected too many times.",
                code="TOO_MANY_REDIRECTS",
                status_code=status.HTTP_400_BAD_REQUEST,
            ) from exc
        except (requests.Timeout, requests.ConnectionError) as exc:
            last_exc = exc
            if attempt == 0:
                time.sleep(0.6)
                continue
        except Exception as exc:
            raise ScraperError(
                detail=f"Could not fetch product URL: {exc}",
                code="NETWORK_ERROR",
                status_code=status.HTTP_502_BAD_GATEWAY,
            ) from exc

    raise ScraperError(
        detail="Timed out connecting to the product page. Please try again.",
        code="SCRAPE_TIMEOUT",
        status_code=status.HTTP_504_GATEWAY_TIMEOUT,
    ) from last_exc


def _detect_page_block(response: requests.Response, html: str) -> None:
    """Raises an explicit structured error when Amazon/Flipkart blocks or hides the page."""
    final_url = str(response.url)
    lower_html = html.lower()

    if response.status_code == 404:
        raise ScraperError(
            detail="Product page not found (404).",
            code="PRODUCT_NOT_FOUND",
            status_code=status.HTTP_404_NOT_FOUND,
            resolved_url=final_url,
        )

    if (
        "validatecaptcha" in lower_html
        or "type the characters you see in this image" in lower_html
        or "enter the characters you see below" in lower_html
        or "sorry, we just need to make sure you're not a robot" in lower_html
        or "please verify you are a human" in lower_html
        or "are you a human" in lower_html
        or "g-recaptcha" in lower_html
        or "cf-turnstile" in lower_html
    ):
        raise ScraperError(
            detail=(
                "The store served a CAPTCHA/bot verification page instead of the product. "
                "Try again shortly or paste the direct canonical product URL."
            ),
            code="CAPTCHA_BLOCKED",
            status_code=status.HTTP_502_BAD_GATEWAY,
            resolved_url=final_url,
        )

    if response.status_code in (403, 429, 503, 529):
        raise ScraperError(
            detail=(
                f"The store blocked automated scraping (HTTP {response.status_code}). "
                "Try again in a moment."
            ),
            code="BOT_BLOCKED",
            status_code=status.HTTP_502_BAD_GATEWAY,
            resolved_url=final_url,
        )

    if response.status_code >= 400:
        raise ScraperError(
            detail=f"Store returned HTTP {response.status_code} for this product URL.",
            code="HTTP_ERROR",
            status_code=status.HTTP_502_BAD_GATEWAY,
            resolved_url=final_url,
        )

    if "access denied" in lower_html and len(lower_html) < 25000:
        raise ScraperError(
            detail="Access denied by the store's anti-bot protection.",
            code="BOT_BLOCKED",
            status_code=status.HTTP_502_BAD_GATEWAY,
            resolved_url=final_url,
        )

    if (
        "unfortunately the page you are looking for has been moved or deleted"
        in lower_html
        or "dogs of amazon" in lower_html
        or (
            "looking for something?" in lower_html
            and "couldn't find that page" in lower_html
        )
    ):
        raise ScraperError(
            detail="Product page was not found or has been removed by the store.",
            code="PRODUCT_NOT_FOUND",
            status_code=status.HTTP_404_NOT_FOUND,
            resolved_url=final_url,
        )

    if "flipkart." in final_url.lower() and (
        "sorry, something went wrong" in lower_html and len(lower_html) < 35000
    ):
        raise ScraperError(
            detail="Flipkart returned an error/block page instead of product details.",
            code="BOT_BLOCKED",
            status_code=status.HTTP_502_BAD_GATEWAY,
            resolved_url=final_url,
        )


def _clean_product_title(raw_title: str) -> str:
    cleaned = re.sub(r"\s+", " ", raw_title).strip()
    cleaned = re.sub(
        r"\s*(?::|\||-)\s*(?:Amazon\.[a-z.]+|Flipkart\.com).*$",
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    cleaned = re.sub(
        r"^Buy\s+(.+?)\s+Online at (?:Low|Best) Prices in India.*$",
        r"\1",
        cleaned,
        flags=re.IGNORECASE,
    )
    return cleaned.strip()


def _normalize_flipkart_image_url(url: Optional[str]) -> Optional[str]:
    """Replaces Flipkart `{@width}/{@height}/{@quality}` image template tokens."""
    if not url:
        return None
    normalized = (
        url.strip()
        .replace("{@width}", "832")
        .replace("{@height}", "832")
        .replace("{@quality}", "90")
    )
    if normalized.startswith("//"):
        normalized = f"https:{normalized}"
    return normalized


def _extract_from_flipkart_state(
    html: str, soup: BeautifulSoup
) -> tuple[Optional[str], Optional[str], Optional[float], Optional[str]]:
    """
    Layer 2: Extracts title, image, and selling price from Flipkart's embedded
    `window.__INITIAL_STATE__` JSON or OpenGraph/product meta tags.
    """
    state_title: Optional[str] = None
    state_image: Optional[str] = None
    state_price: Optional[float] = None
    state_currency: Optional[str] = None

    # 1) Try parsing `window.__INITIAL_STATE__ = {...};` cleanly via JSONDecoder
    marker = "window.__INITIAL_STATE__"
    idx = html.find(marker)
    if idx != -1:
        brace_idx = html.find("{", idx)
        if brace_idx != -1:
            try:
                state_obj, _ = json.JSONDecoder().raw_decode(html, brace_idx)
                if isinstance(state_obj, dict):
                    state_title, state_image, state_price = _walk_flipkart_state_dict(
                        state_obj
                    )
                    if state_price:
                        state_currency = "INR"
            except (json.JSONDecodeError, ValueError):
                pass

    # 2) Regex fallback inside embedded script JSON for finalPrice / sellingPrice / specialPrice
    if not state_price:
        for key in ("finalPrice", "sellingPrice", "specialPrice"):
            match = re.search(
                rf'"{key}"\s*:\s*\{{[^}}]*?"(?:decimalValue|value)"\s*:\s*"?(\d+(?:\.\d{{1,2}})?)"?',
                html,
            )
            if match:
                parsed = _parse_price_number(match.group(1))
                if parsed:
                    state_price = parsed
                    state_currency = "INR"
                    break

    # 3) OpenGraph & product meta fallback
    if not state_title:
        og_title = soup.find("meta", property="og:title")
        if og_title and og_title.get("content"):
            state_title = og_title["content"].strip()

    if not state_image:
        og_img = soup.find("meta", property="og:image")
        if og_img and og_img.get("content"):
            state_image = _normalize_flipkart_image_url(og_img["content"])

    if not state_price:
        meta_price = soup.find("meta", property="product:price:amount")
        if meta_price and meta_price.get("content"):
            state_price = _parse_price_number(meta_price["content"])

    if not state_currency:
        meta_cur = soup.find("meta", property="product:price:currency")
        if meta_cur and meta_cur.get("content"):
            state_currency = _normalize_currency_code(meta_cur["content"])

    return state_title, state_image, state_price, state_currency


def _walk_flipkart_state_dict(
    node: Any,
) -> tuple[Optional[str], Optional[str], Optional[float]]:
    """Walks Flipkart's `__INITIAL_STATE__` tree for titles, media, and finalPrice."""
    found_title: Optional[str] = None
    found_image: Optional[str] = None
    found_price: Optional[float] = None

    stack: list[Any] = [node]
    visited = 0
    while stack and visited < 5000:
        cur = stack.pop()
        visited += 1
        if isinstance(cur, dict):
            if not found_price:
                pricing = cur.get("pricing")
                if isinstance(pricing, dict):
                    for key in ("finalPrice", "sellingPrice", "specialPrice"):
                        price_obj = pricing.get(key)
                        if isinstance(price_obj, dict):
                            val = price_obj.get("decimalValue") or price_obj.get("value")
                            parsed = _parse_price_number(
                                str(val) if val is not None else None
                            )
                            if parsed:
                                found_price = parsed
                                break
                for key in ("finalPrice", "sellingPrice", "specialPrice"):
                    if found_price:
                        break
                    price_obj = cur.get(key)
                    if isinstance(price_obj, dict):
                        val = price_obj.get("decimalValue") or price_obj.get("value")
                        parsed = _parse_price_number(
                            str(val) if val is not None else None
                        )
                        if parsed:
                            found_price = parsed

            if not found_title:
                titles = cur.get("titles")
                if isinstance(titles, dict):
                    raw_t = titles.get("title") or titles.get("superTitle")
                    if isinstance(raw_t, str) and len(raw_t.strip()) > 3:
                        found_title = raw_t.strip()

            if not found_image:
                media = cur.get("media")
                if isinstance(media, dict) and isinstance(media.get("images"), list):
                    for img in media["images"]:
                        if isinstance(img, dict) and isinstance(img.get("url"), str):
                            norm = _normalize_flipkart_image_url(img["url"])
                            if _is_valid_image_url(norm):
                                found_image = norm
                                break

            if found_title and found_image and found_price:
                break
            stack.extend(cur.values())
        elif isinstance(cur, list):
            stack.extend(cur)

    return found_title, found_image, found_price


def _extract_title(
    soup: BeautifulSoup,
    ld_title: Optional[str],
    state_title: Optional[str] = None,
) -> Optional[str]:
    candidates: list[Optional[str]] = [ld_title, state_title]
    for selector in (
        "#productTitle",
        "#title",
        "span.VU-ZEz",
        "h1.yhB1nd span.B_NuCI",
        "span.B_NuCI",
        "h1._6EBuvT span",
        "h1#title span",
        "h1",
    ):
        el = soup.select_one(selector)
        if el and el.get_text(strip=True):
            candidates.append(el.get_text(" ", strip=True))
    og_title = soup.find("meta", property="og:title")
    if og_title and og_title.get("content"):
        candidates.append(og_title["content"])
    if soup.title and soup.title.string:
        candidates.append(soup.title.string)

    generic_titles = {
        "amazon.in",
        "amazon.com",
        "flipkart.com",
        "flipkart",
        "robot check",
        "page not found",
    }
    for candidate in candidates:
        if not candidate:
            continue
        cleaned = _clean_product_title(candidate)
        if cleaned and cleaned.lower() not in generic_titles:
            return cleaned[:180]
    return None


def _is_valid_image_url(url: Optional[str]) -> bool:
    if not url:
        return False
    lower = url.strip().lower()
    return (
        lower.startswith(("http://", "https://"))
        and "transparent-pixel" not in lower
        and "placehold.co" not in lower
    )


def _extract_image_url(
    soup: BeautifulSoup,
    ld_image: Optional[str],
    state_image: Optional[str] = None,
) -> Optional[str]:
    # 1) Layer 1 (JSON-LD) or Layer 2 (embedded state) high-res images
    norm_ld = _normalize_flipkart_image_url(ld_image)
    if _is_valid_image_url(norm_ld):
        return norm_ld

    norm_state = _normalize_flipkart_image_url(state_image)
    if _is_valid_image_url(norm_state):
        return norm_state

    # 2) Amazon high-res image attributes on #landingImage / #imgBlkFront
    for selector in ("#landingImage", "#imgBlkFront", "#main-image"):
        el = soup.select_one(selector)
        if not el:
            continue
        old_hires = el.get("data-old-hires")
        if _is_valid_image_url(old_hires):
            return old_hires.strip()

        dynamic_raw = el.get("data-a-dynamic-image")
        if dynamic_raw:
            try:
                dynamic_map = json.loads(dynamic_raw)
                if isinstance(dynamic_map, dict) and dynamic_map:
                    best_url = max(
                        (
                            (u, dims)
                            for u, dims in dynamic_map.items()
                            if _is_valid_image_url(u)
                            and isinstance(dims, list)
                            and len(dims) >= 2
                        ),
                        key=lambda item: int(item[1][0]) * int(item[1][1]),
                        default=(None, None),
                    )[0]
                    if best_url:
                        return best_url.strip()
            except (json.JSONDecodeError, TypeError, ValueError):
                pass

        src = el.get("src")
        if _is_valid_image_url(src):
            return src.strip()

    # 3) Layer 3: Flipkart DOM + OpenGraph fallbacks
    for selector in (
        "img.DByuf4",
        "img._396cs4._2amPTt._3qGmMb",
        "img._396cs4",
        "img._2r_T1I",
    ):
        fk_img = soup.select_one(selector)
        if fk_img:
            candidate = _normalize_flipkart_image_url(fk_img.get("src"))
            if _is_valid_image_url(candidate):
                return candidate

    og_img = soup.find("meta", property="og:image")
    if og_img and og_img.get("content"):
        candidate = _normalize_flipkart_image_url(og_img["content"])
        if _is_valid_image_url(candidate):
            return candidate

    return None


def _is_strike_or_emi_node(el: Any) -> bool:
    """Rejects MRP strikethrough prices and EMI/installment widgets."""
    ignored_tokens = (
        "a-text-price",
        "yray8j",
        "_3i9_wc",
        "emi",
        "installment",
        "basisprice",
        "mrp",
        "savings",
    )
    node = el
    while node is not None and getattr(node, "name", None):
        if node.get("data-a-strike") == "true":
            return True
        classes = " ".join(node.get("class") or []).lower()
        node_id = (node.get("id") or "").lower()
        if any(tok in classes or tok in node_id for tok in ignored_tokens):
            return True
        node = node.parent
    return False


def _extract_from_a_price(price_el: Any) -> tuple[Optional[float], Optional[str]]:
    """Extracts selling price & currency from an Amazon `.a-price` node."""
    if _is_strike_or_emi_node(price_el):
        return None, None

    symbol_el = price_el.select_one(".a-price-symbol")
    symbol_text = symbol_el.get_text(strip=True) if symbol_el else None
    currency = _detect_currency_from_text(symbol_text)

    whole_el = price_el.select_one(".a-price-whole")
    frac_el = price_el.select_one(".a-price-fraction")
    if whole_el:
        whole_digits = re.sub(r"[^\d]", "", whole_el.get_text(strip=True))
        frac_digits = (
            re.sub(r"[^\d]", "", frac_el.get_text(strip=True)) if frac_el else ""
        )
        if whole_digits:
            combined = f"{whole_digits}.{frac_digits}" if frac_digits else whole_digits
            parsed = _parse_price_number(combined)
            if parsed:
                return parsed, currency

    offscreen = price_el.select_one(".a-offscreen")
    raw = offscreen.get_text(strip=True) if offscreen else price_el.get_text(" ", strip=True)
    parsed = _parse_price_number(raw)
    if parsed:
        return parsed, currency or _detect_currency_from_text(raw)
    return None, None


def _extract_selling_price(
    soup: BeautifulSoup,
    ld_price: Optional[float],
    ld_currency: Optional[str],
    state_price: Optional[float] = None,
    state_currency: Optional[str] = None,
    store: str = "other",
) -> tuple[Optional[float], Optional[str]]:
    """
    Multi-layer selling price extractor (ignoring MRP strikethrough & EMI):
    - Flipkart: Layer 1 (JSON-LD) -> Layer 2 (Embedded State/Meta) -> Layer 3 (DOM)
    - Amazon: Buybox DOM containers first (to avoid stale JSON-LD), then JSON-LD
    """
    if store == "flipkart":
        if ld_price:
            return ld_price, ld_currency
        if state_price:
            return state_price, state_currency

    amazon_containers = (
        "#corePriceDisplay_desktop_feature_div",
        "#corePrice_feature_div",
        "#apex_desktop",
        "#tp_price_block_total_price_ww",
        "#desktop_unifiedPrice",
        "#buybox",
    )
    for container_sel in amazon_containers:
        container = soup.select_one(container_sel)
        if not container:
            continue
        for price_sel in (
            ".priceToPay",
            ".apexPriceToPay",
            ".a-price:not(.a-text-price)",
        ):
            for el in container.select(price_sel):
                price, cur = _extract_from_a_price(el)
                if price:
                    return price, cur

    for selector in (
        "#price_inside_buybox",
        "#newBuyBoxPrice",
        "#priceblock_dealprice",
        "#priceblock_ourprice",
        "div.Nx9bqj.CxhGGd",
        "div.Nx9bqj",
        "div._30jeq3._16Jk6d",
        "div._30jeq3",
        "div.hl05eU div.Nx9bqj",
        "meta[property='product:price:amount']",
    ):
        for el in soup.select(selector):
            if _is_strike_or_emi_node(el):
                continue
            raw = el.get("content") if el.name == "meta" else el.get_text(" ", strip=True)
            price = _parse_price_number(raw)
            if price:
                return price, _detect_currency_from_text(raw)

    if ld_price:
        return ld_price, ld_currency
    if state_price:
        return state_price, state_currency

    return None, None


def scrape_product(
    url: str,
    preferred_currency: Optional[str] = None,
) -> dict[str, Any]:
    """
    Resolves redirects/canonical URL, detects blocks/CAPTCHAs explicitly,
    and extracts real title, high-res image, selling price, ASIN, and currency.
    """
    response = _fetch_page_with_redirects(url, use_mobile=False)
    html = response.text
    # If Flipkart short/desktop request gets a soft-block or empty shell, retry once with mobile UA
    if "flipkart." in str(response.url).lower() and response.status_code in (403, 429, 503, 529):
        response = _fetch_page_with_redirects(url, use_mobile=True)
        html = response.text

    _detect_page_block(response, html)

    final_url = str(response.url)
    store = _detect_store(final_url)
    soup = BeautifulSoup(html, "html.parser")
    asin, canonical_url = _extract_asin_and_canonical(final_url, soup, store)

    # Layer 1: JSON-LD structured data
    ld_title, ld_image, ld_price, ld_currency = _extract_from_json_ld(soup)
    # Layer 2: Embedded state (window.__INITIAL_STATE__) & OpenGraph/meta tags
    state_title, state_image, state_price, state_currency = (
        _extract_from_flipkart_state(html, soup)
    )
    # Layer 3 + combined extraction
    title = _extract_title(soup, ld_title, state_title)
    image_url = _extract_image_url(soup, ld_image, state_image)
    price, scraped_currency = _extract_selling_price(
        soup,
        ld_price=ld_price,
        ld_currency=ld_currency,
        state_price=state_price,
        state_currency=state_currency,
        store=store,
    )

    if not scraped_currency:
        meta_currency = soup.find("meta", property="product:price:currency")
        if meta_currency and meta_currency.get("content"):
            scraped_currency = _normalize_currency_code(meta_currency["content"])

    if not price:
        availability_el = soup.select_one("#availability, #outOfStock")
        avail_text = availability_el.get_text(" ", strip=True).lower() if availability_el else ""
        if "currently unavailable" in avail_text or "out of stock" in avail_text:
            raise ScraperError(
                detail="This product is currently unavailable and has no active price.",
                code="PRODUCT_UNAVAILABLE",
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                resolved_url=canonical_url,
            )
        raise ScraperError(
            detail="Could not extract a live selling price from the product page.",
            code="PRICE_NOT_FOUND",
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            resolved_url=canonical_url,
        )

    if not title:
        raise ScraperError(
            detail="Could not extract the product title from the page.",
            code="TITLE_NOT_FOUND",
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            resolved_url=canonical_url,
        )

    currency = _resolve_currency(
        scraped_currency, preferred_currency, canonical_url, store
    )
    fetched_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    return {
        "title": title,
        "image_url": image_url,
        "current_price": round(price, 2),
        "currency": currency,
        "store": store,
        "asin": asin,
        "canonical_url": canonical_url,
        "fetched_at": fetched_at,
        "scrape_mode": "live",
    }


# ===========================================================================
# Auth & Serialization Helpers
# ===========================================================================

def _build_login_response(user: dict[str, Any]) -> LoginResponse:
    """Formats a SQLite user row for both REST clients and the Flutter AuthSession."""
    display_name = user["full_name"] or (
        user["email"].split("@")[0] if "@" in user["email"] else "User"
    )
    return LoginResponse(
        user_id=user["id"],
        access_token=user["id"],
        token_type="bearer",
        email=user["email"],
        full_name=user["full_name"],
        is_guest=bool(user["is_guest"]),
        created_at=user["created_at"],
        user={
            "id": user["id"],
            "email": user["email"],
            "name": display_name,
        },
    )


def _get_bearer_user_id(authorization: Optional[str] = Header(default=None)) -> str:
    """Reads `Authorization: Bearer <user_id>` and verifies the user exists in SQLite."""
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing Authorization Bearer token. Please sign in again.",
        )
    token = authorization.split(" ", 1)[1].strip()
    user = database.get_user_by_id(token)
    if not user:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Session expired or user not found. Please sign in again.",
        )
    return user["id"]


def _currency_symbol(currency: str) -> str:
    symbols = {
        "INR": "₹",
        "USD": "$",
        "EUR": "€",
        "GBP": "£",
    }
    return symbols.get(currency.upper(), currency)


def generate_10_day_baseline_history(
    current_price: float, fetched_at: Optional[str] = None
) -> list[tuple[float, str]]:
    """
    Seeds a realistic 10-day baseline historical series (`today - 9 days` -> `today`)
    with mild ±2% to ±6% daily fluctuations, anchored strictly to today's exact
    scraped `current_price` on the final point.
    """
    now = datetime.now(timezone.utc)
    final_ts = fetched_at or now.strftime("%Y-%m-%dT%H:%M:%SZ")
    points: list[tuple[float, str]] = []
    is_whole_number = current_price == int(current_price)

    # Walk gently around current_price for the 9 prior days
    for days_ago in range(9, 0, -1):
        ts = (now - timedelta(days=days_ago)).strftime("%Y-%m-%dT%H:%M:%SZ")
        delta_pct = random.choice([-1, 1]) * random.uniform(0.02, 0.06)
        raw_val = max(1.0, current_price * (1.0 + delta_pct))
        historical_price = (
            float(round(raw_val)) if is_whole_number else round(raw_val, 2)
        )
        points.append((historical_price, ts))

    points.append((round(current_price, 2), final_ts))
    return points


def _serialize_flutter_product(
    product_row: dict[str, Any], history_rows: list[dict[str, Any]]
) -> dict[str, Any]:
    """Maps a SQLite product + history to the JSON shape expected by Flutter."""
    target = (
        product_row["target_price"]
        if product_row["target_price"] is not None
        else product_row["current_price"]
    )
    series_prices = (
        [float(h["price"]) for h in history_rows[-10:]]
        if history_rows
        else [float(product_row["current_price"])]
    )
    low_price = round(min(series_prices), 2)
    avg_price = round(sum(series_prices) / len(series_prices), 2)
    high_price = round(max(series_prices), 2)

    return {
        "id": product_row["id"],
        "user_id": product_row["user_id"],
        "title": product_row["title"],
        "url": product_row.get("canonical_url") or product_row["product_url"],
        "product_url": product_row["product_url"],
        "canonical_url": product_row.get("canonical_url") or product_row["product_url"],
        "asin": product_row.get("asin"),
        "image_url": product_row["image_url"] or "",
        "current_price": product_row["current_price"],
        "lowest_price": low_price,
        "highest_price": high_price,
        "low_price": low_price,
        "avg_price": avg_price,
        "high_price": high_price,
        "target_price": target,
        "currency": _currency_symbol(product_row["currency"]),
        "retailer": product_row["store"].capitalize(),
        "store": product_row["store"],
        "last_updated": product_row["last_checked_at"],
        "last_checked_at": product_row["last_checked_at"],
        "created_at": product_row["created_at"],
        "price_history": [
            {
                "id": h["id"],
                "date": h["recorded_at"],
                "recorded_at": h["recorded_at"],
                "price": h["price"],
            }
            for h in history_rows
        ],
    }


def _track_product_for_user(
    user_id: str,
    product_url: str,
    target_price: Optional[float],
    preferred_currency: Optional[str] = None,
) -> tuple[dict[str, Any], list[dict[str, Any]], Literal["live", "existing"]]:
    """Shared tracking logic used by both `POST /products` and `POST /track-product`."""
    user = database.get_user_by_id(user_id)
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"User '{user_id}' not found. Call POST /login first.",
        )

    clean_url = product_url.strip()
    parsed = urlparse(clean_url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Please provide a valid http/https product URL.",
        )

    # Check direct URL match first before hitting the store
    url_asin = _extract_asin_from_url(clean_url)
    existing = database.get_tracked_product_by_user_and_url(
        user_id, clean_url, canonical_url=clean_url, asin=url_asin
    )
    if existing:
        if target_price is not None and target_price > 0:
            existing = database.update_target_price(existing["id"], target_price)
        history = database.get_price_history(existing["id"])
        return existing, history, "existing"

    # Scrape real product data (follows redirects, resolves canonical/ASIN, fails explicitly if blocked)
    scraped = scrape_product(clean_url, preferred_currency=preferred_currency)

    # Re-check duplicates after short URL redirect resolution (e.g. amzn.in -> /dp/<ASIN>)
    existing_after_redirect = database.get_tracked_product_by_user_and_url(
        user_id,
        clean_url,
        canonical_url=scraped["canonical_url"],
        asin=scraped["asin"],
    )
    if existing_after_redirect:
        if target_price is not None and target_price > 0:
            existing_after_redirect = database.update_target_price(
                existing_after_redirect["id"], target_price
            )
        product_row, history = database.append_price_snapshot(
            product_id=existing_after_redirect["id"],
            price=scraped["current_price"],
            recorded_at=scraped["fetched_at"],
            title=scraped["title"],
            image_url=scraped["image_url"],
        )
        return product_row, history, "existing"

    # Dynamic target price when omitted (e.g., 10% below scraped price)
    resolved_target = (
        round(target_price, 2)
        if target_price is not None and target_price > 0
        else float(round(scraped["current_price"] * 0.9))
    )

    # Seed realistic 10-day baseline history anchored to today's real scraped price
    baseline_history = generate_10_day_baseline_history(
        scraped["current_price"], fetched_at=scraped["fetched_at"]
    )

    product_row, history_rows = database.save_tracked_product_with_history(
        user_id=user_id,
        product_url=scraped["canonical_url"],
        canonical_url=scraped["canonical_url"],
        asin=scraped["asin"],
        store=scraped["store"],
        title=scraped["title"],
        image_url=scraped["image_url"],
        currency=scraped["currency"],
        current_price=scraped["current_price"],
        target_price=resolved_target,
        history_points=baseline_history,
    )
    return product_row, history_rows, "live"


def _extract_history_prices(
    raw_history: Optional[list[Any]], fallback_price: float
) -> list[float]:
    """Normalizes price_history items whether sent as floats or {date, price} dicts."""
    if not raw_history:
        return [fallback_price]
    prices: list[float] = []
    for item in raw_history:
        if isinstance(item, (int, float)):
            prices.append(float(item))
        elif isinstance(item, dict) and item.get("price") is not None:
            try:
                prices.append(float(item["price"]))
            except (TypeError, ValueError):
                continue
    return prices or [fallback_price]


# ===========================================================================
# API Endpoints
# ===========================================================================

@app.get("/health")
def health_check():
    """Quick check to verify the FastAPI server is reachable over Wi-Fi."""
    return {"status": "ok", "database": str(database.DB_PATH.name)}


# 1. POST /login
@app.post("/login", response_model=LoginResponse)
def login(payload: LoginRequest):
    """
    Logs in or registers a user in SQLite:
    - If `guest=True`: creates a temporary guest account and returns its `user_id` & token.
    - Otherwise: looks up `email` in `users`. If new, creates the user; if existing,
      verifies the password and returns `user_id` & token.
    """
    if payload.guest:
        guest_email = (
            payload.email.strip().lower()
            if payload.email
            else f"guest_{uuid.uuid4().hex[:8]}@guest.local"
        )
        existing_guest = database.get_user_by_email(guest_email)
        if existing_guest:
            return _build_login_response(existing_guest)

        user = database.create_user(
            email=guest_email,
            password_hash=hash_password(secrets.token_hex(16)),
            full_name=payload.full_name or "Guest Shopper",
            is_guest=True,
        )
        return _build_login_response(user)

    if not payload.email or not payload.password:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Provide both email and password, or set guest=true.",
        )

    existing_user = database.get_user_by_email(payload.email)
    if existing_user:
        if not verify_password(payload.password, existing_user["password_hash"]):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Incorrect password for this email.",
            )
        return _build_login_response(existing_user)

    new_user = database.create_user(
        email=payload.email,
        password_hash=hash_password(payload.password),
        full_name=payload.full_name,
        is_guest=False,
    )
    return _build_login_response(new_user)


# 2a. POST /products (Flutter REST endpoint using Bearer token)
@app.post("/products", status_code=status.HTTP_201_CREATED)
def create_product(
    payload: CreateProductRequest,
    authorization: Optional[str] = Header(default=None),
):
    user_id = _get_bearer_user_id(authorization)
    product_row, history_rows, scrape_mode = _track_product_for_user(
        user_id=user_id,
        product_url=payload.url,
        target_price=payload.target_price,
        preferred_currency=payload.currency,
    )
    return {
        "product": _serialize_flutter_product(product_row, history_rows),
        "scrape_mode": scrape_mode,
    }


# 2b. POST /track-product (Direct endpoint taking explicit user_id)
@app.post(
    "/track-product",
    response_model=TrackProductResponse,
    status_code=status.HTTP_201_CREATED,
)
def track_product(payload: TrackProductRequest):
    """
    Scrapes the product page (with a mock fallback if blocked), saves it in
    `tracked_products`, and seeds 10 days of price points in `price_history`.
    """
    product_row, history_rows, scrape_mode = _track_product_for_user(
        user_id=payload.user_id,
        product_url=payload.product_url,
        target_price=payload.target_price,
        preferred_currency=payload.currency,
    )
    return TrackProductResponse(
        product=TrackedProductResponse(**product_row),
        history=[PricePointResponse(**h) for h in history_rows],
        scrape_mode=scrape_mode,
    )


# 3a. GET /products (Flutter REST endpoint using Bearer token)
@app.get("/products")
def list_products_for_current_user(
    authorization: Optional[str] = Header(default=None),
):
    user_id = _get_bearer_user_id(authorization)
    items = database.get_products_with_history_for_user(user_id)
    return {
        "products": [
            _serialize_flutter_product(entry["product"], entry["history"])
            for entry in items
        ]
    }


# 3b. GET /products/{user_id}
@app.get("/products/{user_id}", response_model=UserProductsResponse)
def get_user_products(user_id: str):
    """
    Returns all tracked products and their historical price points for `user_id`.
    """
    user = database.get_user_by_id(user_id)
    if not user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"User '{user_id}' not found.",
        )

    items = database.get_products_with_history_for_user(user_id)
    return UserProductsResponse(
        user_id=user_id,
        items=[
            ProductWithHistoryResponse(
                product=TrackedProductResponse(**entry["product"]),
                history=[PricePointResponse(**h) for h in entry["history"]],
            )
            for entry in items
        ],
    )


# 3c. POST /products/{product_id}/refresh (Re-scrape and append a new real price snapshot)
@app.post("/products/{product_id}/refresh")
def refresh_product_price(
    product_id: str,
    authorization: Optional[str] = Header(default=None),
):
    user_id = _get_bearer_user_id(authorization)
    existing = database.get_tracked_product_by_id(product_id)
    if not existing or existing["user_id"] != user_id:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Product '{product_id}' not found.",
        )

    url_to_scrape = existing.get("canonical_url") or existing["product_url"]
    scraped = scrape_product(url_to_scrape, preferred_currency=existing["currency"])
    product_row, history_rows = database.append_price_snapshot(
        product_id=product_id,
        price=scraped["current_price"],
        recorded_at=scraped["fetched_at"],
        title=scraped["title"],
        image_url=scraped["image_url"],
    )
    return {
        "product": _serialize_flutter_product(product_row, history_rows),
        "scrape_mode": "live",
    }


# 3d. DELETE /products/{product_id} (Flutter swipe-to-delete endpoint)
@app.delete("/products/{product_id}")
def delete_product(
    product_id: str,
    authorization: Optional[str] = Header(default=None),
):
    user_id = _get_bearer_user_id(authorization)
    deleted = database.delete_tracked_product(product_id, user_id)
    if not deleted:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Product '{product_id}' not found.",
        )
    return {"deleted": True, "id": product_id}


# 4. POST /ai-verdict
@app.post("/ai-verdict", response_model=AiVerdictResponse)
def get_ai_verdict(payload: AiVerdictRequest):
    """
    Uses the Google Gemini API (`google-genai` SDK) to analyze the product's
    current price, target price, and 10-day price history, returning a structured
    'Buy Now' or 'Wait' recommendation.
    """
    api_key = os.getenv("GEMINI_API_KEY", "").strip()
    if not api_key or api_key == "your_gemini_api_key_here":
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="GEMINI_API_KEY is missing. Add your key to backend/.env first.",
        )

    # Load product & history from SQLite if `product_id` was provided (and exists in DB)
    db_product = (
        database.get_tracked_product_by_id(payload.product_id)
        if payload.product_id
        else None
    )

    if db_product:
        history_rows = database.get_price_history(db_product["id"])
        title = db_product["title"]
        current_price = db_product["current_price"]
        target_price = (
            payload.target_price
            if payload.target_price is not None
            else db_product["target_price"]
        )
        currency = _currency_symbol(db_product["currency"])
        history_prices = [h["price"] for h in history_rows]
    else:
        if not payload.title or payload.current_price is None:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Provide either a valid `product_id` OR (`title` and `current_price`).",
            )
        title = payload.title
        current_price = payload.current_price
        target_price = payload.target_price
        currency = payload.currency
        history_prices = _extract_history_prices(payload.price_history, current_price)

    target_text = f"{currency}{target_price}" if target_price is not None else "Not set"
    prompt = (
        f"Product: {title}\n"
        f"Currency: {currency}\n"
        f"Current Price: {current_price}\n"
        f"User Target Price: {target_text}\n"
        f"10-Day Price History (oldest to newest): {history_prices}\n"
    )

    try:
        client = genai.Client(api_key=api_key)
        interaction = client.interactions.create(
            model="gemini-3.8-flash",
            system_instruction=(
                "You are a helpful e-commerce deal advisor. Respond ONLY with a valid JSON object "
                "using these exact keys:\n"
                '- "verdict": one of "BUY_NOW", "WAIT", or "WATCH"\n'
                '- "confidence": float between 0.5 and 0.99\n'
                '- "summary": one crisp sentence summarizing the price position\n'
                '- "reasoning": array of 2 short bullet strings referencing actual numbers\n'
                '- "recommendation": exactly 2 concise sentences starting with "Buy Now:" or "Wait:"'
            ),
            input=prompt,
        )
        raw_text = (interaction.output_text or "").strip()
    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail=f"Gemini API request failed: {exc}",
        ) from exc

    if not raw_text:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Gemini returned an empty recommendation.",
        )

    # Strip optional markdown code fences if present and parse JSON
    cleaned = re.sub(r"^```(?:json)?\s*|\s*```$", "", raw_text, flags=re.IGNORECASE).strip()
    verdict: Literal["BUY_NOW", "WAIT", "WATCH", "NEUTRAL"] = "WATCH"
    confidence = 0.8
    summary = ""
    reasoning: list[str] = []
    recommendation = raw_text

    try:
        parsed_json = json.loads(cleaned)
        if isinstance(parsed_json, dict):
            raw_verdict = str(parsed_json.get("verdict", "WATCH")).upper().strip()
            if raw_verdict in ("BUY_NOW", "WAIT", "WATCH", "NEUTRAL"):
                verdict = raw_verdict  # type: ignore[assignment]
            confidence = max(0.0, min(1.0, float(parsed_json.get("confidence", 0.8))))
            summary = str(parsed_json.get("summary", "")).strip()
            raw_reasons = parsed_json.get("reasoning", [])
            if isinstance(raw_reasons, list):
                reasoning = [str(r).strip() for r in raw_reasons if str(r).strip()]
            recommendation = str(
                parsed_json.get("recommendation") or summary or raw_text
            ).strip()
    except (json.JSONDecodeError, TypeError, ValueError):
        lower_rec = raw_text.lower()
        if lower_rec.startswith("buy now"):
            verdict = "BUY_NOW"
        elif lower_rec.startswith("wait"):
            verdict = "WAIT"
        else:
            verdict = "NEUTRAL"

    if not summary:
        summary = recommendation

    return AiVerdictResponse(
        product_id=payload.product_id,
        verdict=verdict,
        confidence=confidence,
        summary=summary,
        reasoning=reasoning,
        recommendation=recommendation,
        recommended_action=recommendation,
        generated_at=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    )
