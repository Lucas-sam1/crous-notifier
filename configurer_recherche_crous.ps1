$ErrorActionPreference = 'Stop'

# Utilise toujours le chemin absolu du projet, quel que soit le dossier courant.
$ProjectDir = Join-Path $env:USERPROFILE 'CROUS-Notifier\crous-logement-tracker-master'
$EnvFile = Join-Path $ProjectDir '.env'
$ScraperFile = Join-Path $ProjectDir 'scraper.py'
$StateFile = Join-Path $ProjectDir 'state.json'

foreach ($path in @($ProjectDir, $EnvFile, $ScraperFile)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Fichier ou dossier requis introuvable : $path"
    }
}

# Les 27 communes demandées.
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

# Prépare d'abord les changements en mémoire et vérifie que scraper.py
# correspond bien à la version API connue avant de modifier les fichiers.
$ScraperSource = [System.IO.File]::ReadAllText($ScraperFile, [System.Text.Encoding]::UTF8)
$FunctionPattern = '(?s)def _matches_location\(accommodation: dict\) -> bool:\r?\n.*?def _matches_price\(accommodation: dict\) -> bool:\r?\n.*?(?=\r?\ndef _fetch_api_accommodations)'
$FunctionReplacement = @'
def _normalise_city(value: str) -> str:
    """Normalise une commune : accents, tirets, apostrophes et abréviations."""
    value = unicodedata.normalize("NFKD", value or "")
    value = "".join(char for char in value if not unicodedata.combining(char))
    value = value.upper()
    value = re.sub(r"\bCEDEX\b.*$", "", value)
    value = re.sub(r"\bST\b", "SAINT", value)
    value = re.sub(r"\bSTE\b", "SAINTE", value)
    # Retire le numéro d'arrondissement éventuel : PARIS 15 -> PARIS.
    value = re.sub(r"\s+\d{1,2}$", "", value.strip())
    value = re.sub(r"[^A-Z0-9]+", " ", value).strip()
    return " ".join(value.split())


def _matches_location(accommodation: dict) -> bool:
    """Compare la commune située après le code postal, jamais un mot de l'adresse.

    Cela évite qu'une adresse à Orsay contenant le texte 'Université de Paris-Saclay'
    soit prise à tort pour un logement situé à Paris.
    """
    if not LOCATIONS:
        return True

    address = accommodation.get("address", "")
    city = _extract_city(address)
    if not city:
        return False

    wanted = {_normalise_city(location) for location in LOCATIONS}
    return _normalise_city(city) in wanted


def _matches_price(accommodation: dict) -> bool:
    """Applique strictement le plafond : un loyer inconnu ne passe pas le filtre."""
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
    throw 'La structure actuelle de scraper.py ne correspond pas à la version attendue. Aucun fichier n’a été modifié.'
}
$UpdatedScraper = $Regex.Replace($ScraperSource, $FunctionReplacement, 1)
if ($UpdatedScraper -notmatch '(?m)^import unicodedata\s*$') {
    if ($UpdatedScraper -match '(?m)^import re\s*$') {
        $UpdatedScraper = [regex]::Replace($UpdatedScraper, '(?m)^import re\s*$', "import re`r`nimport unicodedata", 1)
    }
    else {
        throw 'Impossible d’ajouter import unicodedata dans scraper.py. Aucun fichier n’a été modifié.'
    }
}

# Met à jour .env sans toucher aux autres variables et sans laisser de doublons.
$EnvLines = [System.Collections.Generic.List[string]]::new()
$SeenLocations = $false
$SeenPrice = $false
foreach ($line in [System.IO.File]::ReadAllLines($EnvFile, [System.Text.Encoding]::UTF8)) {
    if ($line -match '^\s*(?:export\s+)?LOCATIONS\s*=') {
        if (-not $SeenLocations) {
            [void]$EnvLines.Add("LOCATIONS=$LocationsValue")
            $SeenLocations = $true
        }
    }
    elseif ($line -match '^\s*(?:export\s+)?MAX_PRICE\s*=') {
        if (-not $SeenPrice) {
            [void]$EnvLines.Add("MAX_PRICE=$MaxPriceValue")
            $SeenPrice = $true
        }
    }
    else {
        [void]$EnvLines.Add($line)
    }
}
if (-not $SeenLocations) { [void]$EnvLines.Add("LOCATIONS=$LocationsValue") }
if (-not $SeenPrice) { [void]$EnvLines.Add("MAX_PRICE=$MaxPriceValue") }

# Sauvegardes horodatées avant toute écriture.
$Stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$EnvBackup = "$EnvFile.backup_$Stamp"
$ScraperBackup = "$ScraperFile.backup_$Stamp"
Copy-Item -LiteralPath $EnvFile -Destination $EnvBackup
Copy-Item -LiteralPath $ScraperFile -Destination $ScraperBackup
if (Test-Path -LiteralPath $StateFile) {
    Copy-Item -LiteralPath $StateFile -Destination "$StateFile.backup_$Stamp"
}

[System.IO.File]::WriteAllLines($EnvFile, $EnvLines.ToArray(), [System.Text.UTF8Encoding]::new($false))
[System.IO.File]::WriteAllText($ScraperFile, $UpdatedScraper, [System.Text.UTF8Encoding]::new($false))

# Important : load_dotenv() n'écrase pas une variable déjà présente dans
# l'environnement du processus. On fixe donc aussi les valeurs de ce PowerShell.
$env:LOCATIONS = $LocationsValue
$env:MAX_PRICE = $MaxPriceValue

Push-Location -LiteralPath $ProjectDir
try {
    @'
import os
os.environ["LOCATIONS"] = os.environ.get("LOCATIONS", "")
os.environ["MAX_PRICE"] = os.environ.get("MAX_PRICE", "450")

import config
import scraper

expected = [
    "Épinay-sur-Seine", "Pierrefitte-sur-Seine", "Paris", "Garges-lès-Gonesse",
    "Saint-Ouen-sur-Seine", "La Courneuve", "L'Île-Saint-Denis", "Aubervilliers",
    "Stains", "Villetaneuse", "Sarcelles", "Villiers-le-Bel", "Enghien-les-Bains",
    "Montmorency", "Deuil-la-Barre", "Ermont", "Eaubonne", "Gennevilliers",
    "Villeneuve-la-Garenne", "Asnières-sur-Seine", "Clichy", "Pantin", "Bobigny",
    "Le Bourget", "Drancy", "Aulnay-sous-Bois", "Goussainville"
]
assert len(config.LOCATIONS) == 27, f"Nombre de villes inattendu : {len(config.LOCATIONS)}"
assert config.MAX_PRICE == 450, f"Plafond inattendu : {config.MAX_PRICE}"

# Vérifie la comparaison exacte de commune : Orsay ne doit pas passer juste
# parce que l'adresse contient le nom de Paris-Saclay.
assert scraper._matches_location({"address": "Rue du château 91400 Orsay"}) is False
assert scraper._matches_location({"address": "12 rue de Paris 93800 Épinay-sur-Seine"}) is True
assert scraper._matches_location({"address": "10 rue Exemple 75015 Paris"}) is True
assert scraper._matches_price({"price_min": 450}) is True
assert scraper._matches_price({"price_min": 450.01}) is False
assert scraper._matches_price({"price_min": None}) is False

print("Configuration vérifiée :")
print(f"- Villes : {len(config.LOCATIONS)}")
print(f"- Loyer maximum : {config.MAX_PRICE} €")
print("- Correspondance sur la commune réelle : OK")
print("- Orsay rejeté, Paris et Épinay-sur-Seine acceptés : OK")
print("- Loyers <= 450 € acceptés ; loyers > 450 € ou inconnus rejetés : OK")

# Synchronise l'état initial avec les annonces qui correspondent aux nouveaux
# critères, sans envoyer de notification pour les annonces déjà en ligne.
items = scraper.fetch_all_accommodations()
for item in items:
    item["id"] = str(item["id"])
ids = {item["id"] for item in items}

from state import load_state, save_state
previous = load_state()
save_state(previous | ids, items)

print("\nInitialisation terminée sans notification Telegram.")
print(f"Logements correspondant aux critères actuellement : {len(items)}")
print(f"Nouveaux identifiants de référence ajoutés : {len(ids - previous)}")
print(f"Identifiants suivis au total : {len(previous | ids)}")
'@ | python -
    if ($LASTEXITCODE -ne 0) {
        throw "Le contrôle ou la synchronisation Python a échoué (code $LASTEXITCODE). Les sauvegardes sont conservées."
    }
}
finally {
    Pop-Location
}

Write-Host "`nFiltres appliqués avec succès : 27 villes, loyer maximum 450 € / mois." -ForegroundColor Green
Write-Host "Sauvegarde .env : $EnvBackup" -ForegroundColor DarkGray
Write-Host "Sauvegarde scraper.py : $ScraperBackup" -ForegroundColor DarkGray
Write-Host 'Les critères de ville sont maintenant comparés à la commune après le code postal.' -ForegroundColor Green
Write-Host "`nPour démarrer ensuite la surveillance :" -ForegroundColor Cyan
Write-Host "Set-Location `"$ProjectDir`""
Write-Host 'python main.py'
