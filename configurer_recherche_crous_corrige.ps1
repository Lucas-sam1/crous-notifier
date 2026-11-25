$ErrorActionPreference = 'Stop'

# Compatible Windows PowerShell 5.1 / PowerShell 7.
$ProjectDir = Join-Path $env:USERPROFILE 'CROUS-Notifier\crous-logement-tracker-master'
$EnvFile = Join-Path $ProjectDir '.env'
$ScraperFile = Join-Path $ProjectDir 'scraper.py'
$StateFile = Join-Path $ProjectDir 'state.json'

foreach ($path in @($ProjectDir, $EnvFile, $ScraperFile)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Fichier ou dossier requis introuvable : $path"
    }
}

# Les 27 communes de la recherche.
$Locations = @(
    'Épinay-sur-Seine',
    'Pierrefitte-sur-Seine',
    'Paris',
    'Garges-lès-Gonesse',
    'Saint-Ouen-sur-Seine',
    'La Courneuve',
    "L'Île-Saint-Denis",
    'Aubervilliers',
    'Stains',
    'Villetaneuse',
    'Sarcelles',
    'Villiers-le-Bel',
    'Enghien-les-Bains',
    'Montmorency',
    'Deuil-la-Barre',
    'Ermont',
    'Eaubonne',
    'Gennevilliers',
    'Villeneuve-la-Garenne',
    'Asnières-sur-Seine',
    'Clichy',
    'Pantin',
    'Bobigny',
    'Le Bourget',
    'Drancy',
    'Aulnay-sous-Bois',
    'Goussainville'
)
$LocationsValue = $Locations -join ','
$MaxPriceValue = '450'

# Lire le scraper et remplacer uniquement les deux fonctions de filtrage.
$Utf8 = [System.Text.Encoding]::UTF8
$ScraperSource = [System.IO.File]::ReadAllText($ScraperFile, $Utf8)
$FunctionPattern = '(?s)(?:def _normalise_city\(value: str\) -> str:.*?\r?\n\r?\n)?def _matches_location\(accommodation: dict\) -> bool:.*?def _matches_price\(accommodation: dict\) -> bool:.*?(?=\r?\ndef _fetch_api_accommodations)'
$FunctionReplacement = @'
def _normalise_city(value: str) -> str:
    """Normalise accents, apostrophes, tirets, cedex et variantes usuelles."""
    value = unicodedata.normalize("NFKD", str(value or ""))
    value = "".join(char for char in value if not unicodedata.combining(char))
    value = value.upper().replace("’", "'")
    value = re.sub(r"\bCEDEX\b.*$", "", value)
    value = re.sub(r"\bSTE\b", "SAINTE", value)
    value = re.sub(r"\bST\b", "SAINT", value)
    value = re.sub(r"\bPARIS\s+\d{1,2}(?:E|ER|EME)?\b", "PARIS", value)
    value = re.sub(r"\s+\d{1,2}$", "", value.strip())
    value = re.sub(r"[^A-Z0-9]+", " ", value).strip()
    return " ".join(value.split())


def _city_from_address(address: str) -> str | None:
    """Extrait la commune apres le code postal, sans chercher dans la rue."""
    match = re.search(r"\b\d{5}\s+(.+)$", str(address or "").strip())
    if not match:
        return None
    city = match.group(1).strip(" ,;.-")
    city = re.split(r"\b(?:CEDEX|BP|CS)\b", city, maxsplit=1, flags=re.IGNORECASE)[0]
    return city.strip(" ,;.-") or None


def _matches_location(accommodation: dict) -> bool:
    """N'accepte que les adresses dont la commune correspond a la liste."""
    if not LOCATIONS:
        return True
    city = _city_from_address(accommodation.get("address", ""))
    if not city:
        return False
    wanted = {_normalise_city(location) for location in LOCATIONS}
    return _normalise_city(city) in wanted


def _matches_price(accommodation: dict) -> bool:
    """Applique le plafond mensuel ; un loyer non renseigne est exclu."""
    if MAX_PRICE is None:
        return True
    price = accommodation.get("price_min")
    if price is None:
        return False
    try:
        return float(price) <= float(MAX_PRICE)
    except (TypeError, ValueError):
        return False
'@
$Regex = [regex]::new($FunctionPattern)
if (-not $Regex.IsMatch($ScraperSource)) {
    throw 'Impossible de localiser les fonctions de filtrage dans scraper.py. Aucun changement applique.'
}
$UpdatedScraper = $Regex.Replace($ScraperSource, $FunctionReplacement, 1)
if ($UpdatedScraper -notmatch '(?m)^import unicodedata\s*$') {
    if ($UpdatedScraper -match '(?m)^import re\s*$') {
        $UpdatedScraper = [regex]::Replace($UpdatedScraper, '(?m)^import re\s*$', "import re`r`nimport unicodedata", 1)
    }
    else {
        throw 'Impossible d ajouter import unicodedata dans scraper.py.'
    }
}

# Mettre a jour .env tout en conservant les autres parametres.
$EnvLines = [System.Collections.Generic.List[string]]::new()
$HasLocations = $false
$HasPrice = $false
foreach ($line in [System.IO.File]::ReadAllLines($EnvFile, $Utf8)) {
    if ($line -match '^\s*(?:export\s+)?LOCATIONS\s*=') {
        if (-not $HasLocations) {
            [void]$EnvLines.Add("LOCATIONS=$LocationsValue")
            $HasLocations = $true
        }
    }
    elseif ($line -match '^\s*(?:export\s+)?MAX_PRICE\s*=') {
        if (-not $HasPrice) {
            [void]$EnvLines.Add("MAX_PRICE=$MaxPriceValue")
            $HasPrice = $true
        }
    }
    else {
        $cleanLine = $line.TrimStart([char]0xFEFF)
        [void]$EnvLines.Add($cleanLine)
    }
}
if (-not $HasLocations) { [void]$EnvLines.Add("LOCATIONS=$LocationsValue") }
if (-not $HasPrice) { [void]$EnvLines.Add("MAX_PRICE=$MaxPriceValue") }

# Sauvegarder les fichiers avant toute modification.
$Stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$EnvBackup = "$EnvFile.backup_$Stamp"
$ScraperBackup = "$ScraperFile.backup_$Stamp"
Copy-Item -LiteralPath $EnvFile -Destination $EnvBackup
Copy-Item -LiteralPath $ScraperFile -Destination $ScraperBackup
if (Test-Path -LiteralPath $StateFile) {
    Copy-Item -LiteralPath $StateFile -Destination "$StateFile.backup_$Stamp"
}

try {
    [System.IO.File]::WriteAllLines($EnvFile, $EnvLines.ToArray(), [System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText($ScraperFile, $UpdatedScraper, [System.Text.UTF8Encoding]::new($false))

    # Garantir que ce processus Python charge les criteres ecrits ci-dessus.
    $env:LOCATIONS = $LocationsValue
    $env:MAX_PRICE = $MaxPriceValue

    Push-Location -LiteralPath $ProjectDir
    try {
        # Le code transmis a Python est volontairement ASCII-only : cela evite
        # les pertes d'accents dans le pipe Windows PowerShell 5.1.
        @'
import os
import config
import scraper

assert len(config.LOCATIONS) == 27, "Expected 27 configured cities; got %s" % len(config.LOCATIONS)
assert config.MAX_PRICE == 450, "Unexpected MAX_PRICE: %r" % (config.MAX_PRICE,)

# Test UTF-8 sans litteraux accentues dans le pipe PowerShell : reutilise
# directement le premier nom lu depuis le fichier .env.
probe_city = config.LOCATIONS[0]
assert scraper._matches_location({"address": "12 rue Exemple 93800 " + probe_city})
assert not scraper._matches_location({"address": "Rue du chateau 91400 Orsay"})
assert scraper._matches_location({"address": "10 rue Exemple 75015 Paris"})
assert scraper._matches_price({"price_min": 450})
assert not scraper._matches_price({"price_min": 450.01})
assert not scraper._matches_price({"price_min": None})

print("Configuration valide : 27 cities; max price 450 EUR.")
print("City exact-match and price filter: OK.")

# Import et appels faits dans ce processus : aucun message Telegram n'est envoye.
items = scraper.fetch_all_accommodations()
items = [dict(item, id=str(item["id"])) for item in items]
ids = {item["id"] for item in items}

from state import load_state, save_state
previous = load_state()
save_state(previous | ids, items)

print("Initial state synchronized without Telegram notifications.")
print("Matching listings:", len(items))
print("New IDs added to baseline:", len(ids - previous))
print("Total tracked IDs:", len(previous | ids))
'@ | python -
        if ($LASTEXITCODE -ne 0) {
            throw "Validation Python echouee (code $LASTEXITCODE). Les sauvegardes sont conservees."
        }
    }
    finally {
        Pop-Location
    }
}
catch {
    Write-Host "Erreur : $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Les sauvegardes restent disponibles :" -ForegroundColor Yellow
    Write-Host $EnvBackup
    Write-Host $ScraperBackup
    throw
}

Write-Host "`nFiltres configures : 27 villes et loyer maximum de 450 EUR/mois." -ForegroundColor Green
Write-Host "Sauvegarde .env : $EnvBackup" -ForegroundColor DarkGray
Write-Host "Sauvegarde scraper.py : $ScraperBackup" -ForegroundColor DarkGray
Write-Host "Aucune notification n'a ete envoyee pendant la synchronisation." -ForegroundColor Green
Write-Host "`nPour demarrer la surveillance : python main.py" -ForegroundColor Cyan
