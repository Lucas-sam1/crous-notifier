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

# L'outil 48 est celui utilisÃ© par l'API vÃ©rifiÃ©e dans le projet.
API_TOOL_ID: int = int(os.getenv("CROUS_TOOL_ID", "48"))
API_SEARCH_URL = f"{BASE_URL}/api/fr/search/{API_TOOL_ID}"

# ConservÃ© pour compatibilitÃ© avec les autres modules du projet.
SEARCH_URL = f"{BASE_URL}/tools/{API_TOOL_ID}/search"

HEROKU_API_KEY: str = os.getenv("HEROKU_API_KEY", "")
HEROKU_APP_NAME: str = os.getenv("HEROKU_APP_NAME", "")
WEB_PASSWORD: str = os.getenv("WEB_PASSWORD", "")
PORT: int = int(os.getenv("PORT", "5000"))
