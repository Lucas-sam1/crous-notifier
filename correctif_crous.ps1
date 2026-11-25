$ErrorActionPreference = 'Stop'

$projectRoot = Join-Path $env:USERPROFILE 'CROUS-Notifier\crous-logement-tracker-master'
if (-not (Test-Path $projectRoot)) {
    throw "Dossier du projet introuvable : $projectRoot"
}
Set-Location $projectRoot

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
foreach ($file in @('scraper.py', 'config.py')) {
    if (Test-Path $file) {
        Copy-Item $file "$file.bak-$stamp" -Force
    }
}

@'
import os
from dotenv import load_dotenv

load_dotenv()

TELEGRAM_BOT_TOKEN: str = os.environ["TELEGRAM_BOT_TOKEN"]
TELEGRAM_CHAT_ID: str = os.environ["TELEGRAM_CHAT_ID"]

LOCATIONS: list[str] = [
    loc.strip().upper()
    for loc in os.getenv("LOCATIONS", "").split(",")
    if loc.strip()
]

CHECK_INTERVAL_MINUTES: int = int(os.getenv("CHECK_INTERVAL_MINUTES", "10"))

_max_price = os.getenv("MAX_PRICE", "").strip()
MAX_PRICE: int | None = int(_max_price) if _max_price else None

USE_AUTH: bool = os.getenv("USE_AUTH", "false").strip().lower() == "true"

COOKIES_FILE = "cookies.json"
STATE_FILE = "state.json"
BASE_URL = "https://trouverunlogement.lescrous.fr"

# L'outil 48 est celui utilisé par l'API vérifiée dans le projet.
API_TOOL_ID: int = int(os.getenv("CROUS_TOOL_ID", "48"))
API_SEARCH_URL = f"{BASE_URL}/api/fr/search/{API_TOOL_ID}"

# Conservé pour compatibilité avec les autres modules du projet.
SEARCH_URL = f"{BASE_URL}/tools/{API_TOOL_ID}/search"

HEROKU_API_KEY: str = os.getenv("HEROKU_API_KEY", "")
HEROKU_APP_NAME: str = os.getenv("HEROKU_APP_NAME", "")
WEB_PASSWORD: str = os.getenv("WEB_PASSWORD", "")
PORT: int = int(os.getenv("PORT", "5000"))
'@ | Set-Content -Path .\config.py -Encoding utf8

@'
"""Récupération des logements CROUS via l'API JSON officielle."""

import json
import math
import re
import time
import requests

from config import (
    BASE_URL,
    API_SEARCH_URL,
    API_TOOL_ID,
    COOKIES_FILE,
    LOCATIONS,
    MAX_PRICE,
    USE_AUTH,
)

HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        "AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/122.0.0.0 Safari/537.36"
    ),
    "Accept": "application/ld+json, application/json",
    "Content-Type": "application/json",
    "Accept-Language": "fr-FR,fr;q=0.9",
    "Origin": BASE_URL,
    "Referer": f"{BASE_URL}/",
}

# L'API utilise une pagination commençant à 1 : page=0 retombe sur la page 1.
# Si le serveur limite pageSize ou chevauche certaines pages, la seconde passe
# avec des tranches de 40 récupère les identifiants manquants sans doublons.
PAGE_SIZE_PASSES = (250, 40)


def _build_session() -> requests.Session:
    session = requests.Session()
    session.headers.update(HEADERS)

    if USE_AUTH:
        try:
            from auth import ensure_cookies_file
            ensure_cookies_file()
            with open(COOKIES_FILE, encoding="utf-8-sig") as f:
                cookies = json.load(f)
            for cookie in cookies:
                name = cookie.get("name")
                value = cookie.get("value")
                if name and value is not None:
                    domain = cookie.get("domain")
                    if domain:
                        session.cookies.set(name, value, domain=domain)
                    else:
                        session.cookies.set(name, value)
            print("[CROUS] Cookies de connexion chargés.")
        except FileNotFoundError:
            print(f"[CROUS] {COOKIES_FILE} introuvable : requête anonyme.")
        except Exception as exc:
            print(f"[CROUS] Impossible de charger les cookies : {exc}")

    return session


def _payload(page: int, page_size: int) -> dict:
    return {
        "precision": 5,
        "need_aggregation": True,
        "pageSize": page_size,
        "page": page,
        "sector": None,
        "idTool": API_TOOL_ID,
        "occupationModes": [],
        "equipment": [],
        "price": {"min": 0, "max": None},
        "location": None,
    }


def _post_page(session: requests.Session, page: int, page_size: int) -> dict:
    response = session.post(
        API_SEARCH_URL,
        json=_payload(page, page_size),
        timeout=30,
    )
    response.raise_for_status()

    try:
        data = response.json()
    except ValueError as exc:
        raise RuntimeError(
            "L'API CROUS n'a pas renvoyé de JSON. Vérifie la session/cookies."
        ) from exc

    results = data.get("results")
    if not isinstance(results, dict):
        raise RuntimeError(f"Réponse API CROUS inattendue : {str(data)[:500]}")
    return results


def _total_count(results: dict) -> int:
    total = results.get("total", 0)
    if isinstance(total, dict):
        total = total.get("value", 0)
    try:
        return int(total or 0)
    except (TypeError, ValueError):
        return 0


def _effective_page_size(results: dict, items: list, requested: int) -> int:
    value = results.get("pageSize")
    try:
        value = int(value)
    except (TypeError, ValueError):
        value = 0
    return max(1, value or len(items) or requested)


def _collect_pass(
    session: requests.Session,
    requested_page_size: int,
    collected: dict[str, dict],
) -> tuple[int, int]:
    """Récupère toutes les pages de cette passe, avec des pages numérotées dès 1."""
    first = _post_page(session, page=1, page_size=requested_page_size)
    items = first.get("items") or []
    total = _total_count(first)
    page_size = _effective_page_size(first, items, requested_page_size)

    def merge(page_items: list) -> None:
        for item in page_items:
            if not isinstance(item, dict) or item.get("id") is None:
                continue
            collected[str(item["id"])] = item

    merge(items)

    page_count = math.ceil(total / page_size) if total else (1 if items else 0)
    page_count = min(page_count, 100)

    for page in range(2, page_count + 1):
        time.sleep(0.2)
        results = _post_page(session, page=page, page_size=requested_page_size)
        page_items = results.get("items") or []
        if not page_items:
            break
        merge(page_items)
        total = max(total, _total_count(results))

    return total, page_size


def _rent_euros(item: dict) -> float | None:
    rents = []
    for mode in item.get("occupationModes") or []:
        rent = mode.get("rent") or {}
        amount = rent.get("min")
        if amount is None:
            amount = rent.get("max")
        if amount is not None:
            try:
                rents.append(float(amount) / 100.0)
            except (TypeError, ValueError):
                pass
    return min(rents) if rents else None


def _format_price(price: float | None) -> str:
    if price is None:
        return "Loyer non communiqué"
    return f"{price:.2f}".replace(".", ",") + " €"


def _to_accommodation(item: dict) -> dict:
    residence = item.get("residence") or {}
    acc_id = str(item["id"])
    price_min = _rent_euros(item)
    return {
        "id": acc_id,
        "name": item.get("label") or residence.get("label") or f"Logement CROUS {acc_id}",
        "address": residence.get("address") or "Adresse non communiquée",
        "price": _format_price(price_min),
        "price_min": price_min,
        "url": f"{BASE_URL}/tools/{API_TOOL_ID}/accommodations/{acc_id}",
        "image_url": None,
    }


def _extract_city(address: str) -> str | None:
    match = re.search(r"\b\d{5}\s+(.+)$", address.strip())
    return match.group(1).strip() if match else None


def _matches_location(accommodation: dict) -> bool:
    if not LOCATIONS:
        return True
    address = accommodation.get("address", "").upper()
    return any(location in address for location in LOCATIONS)


def _matches_price(accommodation: dict) -> bool:
    if MAX_PRICE is None:
        return True
    price = accommodation.get("price_min")
    return price is None or price <= MAX_PRICE


def _fetch_api_accommodations(polite_delay: bool = True) -> list[dict]:
    session = _build_session()
    raw_by_id: dict[str, dict] = {}
    api_total = 0

    for requested_size in PAGE_SIZE_PASSES:
        before = len(raw_by_id)
        total, effective_size = _collect_pass(session, requested_size, raw_by_id)
        api_total = max(api_total, total)
        print(
            f"[CROUS] passe pageSize={requested_size} "
            f"(taille effective={effective_size}) : "
            f"{len(raw_by_id) - before} nouveaux identifiants, "
            f"{len(raw_by_id)} uniques au total."
        )
        if api_total and len(raw_by_id) >= api_total:
            break
        if polite_delay:
            time.sleep(0.4)

    if api_total and len(raw_by_id) < api_total:
        print(
            f"[CROUS] Attention : {len(raw_by_id)}/{api_total} fiches API distinctes "
            "ont été récupérées. Le serveur a renvoyé des pages qui se chevauchent."
        )
    else:
        print(f"[CROUS] Fiches API distinctes récupérées : {len(raw_by_id)}.")

    accommodations = []
    for item in raw_by_id.values():
        # Le bot ne notifie que les logements réellement disponibles.
        if item.get("available") is False:
            continue
        if item.get("inUnavailabilityPeriod") is True:
            continue
        accommodations.append(_to_accommodation(item))

    print(f"[CROUS] Logements disponibles avant filtres locaux : {len(accommodations)}.")
    return accommodations


def fetch_all_accommodations() -> list[dict]:
    accommodations = _fetch_api_accommodations()
    filtered = [
        item for item in accommodations
        if _matches_location(item) and _matches_price(item)
    ]
    print(f"[CROUS] Après filtres LOCATIONS/MAX_PRICE : {len(filtered)} logement(s).")
    return filtered


def get_all_cities(polite_delay: bool = True) -> list[str]:
    accommodations = _fetch_api_accommodations(polite_delay=polite_delay)
    cities = set()
    for item in accommodations:
        city = _extract_city(item.get("address", ""))
        if city:
            cities.add(city)
    return sorted(cities)
'@ | Set-Content -Path .\scraper.py -Encoding utf8

python -m py_compile .\config.py .\scraper.py .\notifier.py .\state.py
if ($LASTEXITCODE -ne 0) {
    throw 'La vérification syntaxique Python a échoué. Les sauvegardes .bak-* sont conservées.'
}

Write-Host "`nCorrectif appliqué." -ForegroundColor Green
Write-Host "Fichiers modifiés : config.py, scraper.py"
Write-Host "Sauvegardes : config.py.bak-$stamp et scraper.py.bak-$stamp"
Write-Host "state.py, notifier.py et state.json n'ont pas été modifiés."
Write-Host "Pour lancer le bot : python main.py"
