$ErrorActionPreference = 'Stop'

# Chemin absolu : le script fonctionne même si PowerShell a été ouvert
# depuis C:\Windows\System32 ou un autre dossier.
$ProjectDir = Join-Path $env:USERPROFILE 'CROUS-Notifier\crous-logement-tracker-master'
$EnvFile = Join-Path $ProjectDir '.env'
$StateFile = Join-Path $ProjectDir 'state.json'

if (-not (Test-Path -LiteralPath $ProjectDir -PathType Container)) {
    throw "Dossier du projet introuvable : $ProjectDir"
}
if (-not (Test-Path -LiteralPath $EnvFile -PathType Leaf)) {
    throw "Fichier .env introuvable : $EnvFile. Aucune modification effectuée."
}

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$EnvBackup = Join-Path $ProjectDir ".env.backup_$stamp"
$StateBackup = Join-Path $ProjectDir "state.backup_$stamp.json"

# Sauvegardes avant toute modification.
Copy-Item -LiteralPath $EnvFile -Destination $EnvBackup
if (Test-Path -LiteralPath $StateFile -PathType Leaf) {
    Copy-Item -LiteralPath $StateFile -Destination $StateBackup
}

# Vider toutes les déclarations actives de LOCATIONS et MAX_PRICE,
# y compris si elles apparaissent plusieurs fois dans le fichier.
$lines = [System.Collections.Generic.List[string]]::new()
foreach ($line in [System.IO.File]::ReadAllLines($EnvFile)) {
    if ($line -match '^\s*(?:export\s+)?LOCATIONS\s*=') {
        [void]$lines.Add('LOCATIONS=')
    }
    elseif ($line -match '^\s*(?:export\s+)?MAX_PRICE\s*=') {
        [void]$lines.Add('MAX_PRICE=')
    }
    else {
        [void]$lines.Add($line)
    }
}

if (-not (($lines | Where-Object { $_ -match '^\s*LOCATIONS\s*=' }).Count)) {
    [void]$lines.Add('LOCATIONS=')
}
if (-not (($lines | Where-Object { $_ -match '^\s*MAX_PRICE\s*=' }).Count)) {
    [void]$lines.Add('MAX_PRICE=')
}

[System.IO.File]::WriteAllLines(
    $EnvFile,
    $lines.ToArray(),
    [System.Text.UTF8Encoding]::new($false)
)

Write-Host "Filtres locaux vidés dans : $EnvFile" -ForegroundColor Green
Write-Host "Sauvegarde .env : $EnvBackup" -ForegroundColor DarkGray
if (Test-Path -LiteralPath $StateBackup) {
    Write-Host "Sauvegarde state.json : $StateBackup" -ForegroundColor DarkGray
}

# Imposer également les valeurs vides au processus Python lancé ci-dessous.
# Cela neutralise d'éventuelles variables d'environnement héritées de Windows.
$env:LOCATIONS = ''
$env:MAX_PRICE = ''

Push-Location -LiteralPath $ProjectDir
try {
    @'
import sys

# Garantit que la configuration chargée dans ce processus n'applique
# aucun filtre local de ville ou de prix.
import os
os.environ["LOCATIONS"] = ""
os.environ["MAX_PRICE"] = ""

from config import LOCATIONS, MAX_PRICE
if LOCATIONS or MAX_PRICE is not None:
    raise RuntimeError(
        f"Filtres encore actifs après correction : LOCATIONS={LOCATIONS!r}, MAX_PRICE={MAX_PRICE!r}"
    )

from scraper import fetch_all_accommodations
items = fetch_all_accommodations()

# Un résultat vide n'est pas considéré comme une synchronisation valide :
# on ne touche donc pas à l'historique dans ce cas.
if not items:
    raise RuntimeError(
        "Aucun logement retourné. state.json n'a pas été synchronisé pour éviter de fausser l'historique."
    )

# Les clés de state.json et les comparaisons de notifier.py sont des chaînes.
for item in items:
    if item.get("id") is None:
        raise RuntimeError("Une fiche reçue ne contient pas d'identifiant ; synchronisation annulée.")
    item["id"] = str(item["id"])

ids = {item["id"] for item in items}
if not ids:
    raise RuntimeError("Aucun identifiant exploitable ; synchronisation annulée.")

from state import load_state, save_state
known_before = load_state()
all_known = known_before | ids

# Enregistre les fiches actuelles sans envoyer de message Telegram.
# save_state conserve les first_seen déjà présents.
save_state(all_known, items)

print("\n========== SYNCHRONISATION TERMINEE ==========")
print(f"Filtres LOCATIONS : {LOCATIONS!r}")
print(f"Filtre MAX_PRICE  : {MAX_PRICE!r}")
print(f"Logements récupérés : {len(items)}")
print(f"Identifiants uniques : {len(ids)}")
print(f"Déjà suivis avant synchronisation : {len(known_before)}")
print(f"Total d'identifiants suivis après synchronisation : {len(all_known)}")
print("Notifications envoyées pendant cette opération : 0")
'@ | python -

    if ($LASTEXITCODE -ne 0) {
        throw "La synchronisation Python a échoué (code $LASTEXITCODE). Les sauvegardes sont conservées."
    }
}
finally {
    Pop-Location
}

Write-Host "`nCorrection terminée. Tu peux maintenant lancer :" -ForegroundColor Green
Write-Host "  Set-Location `"$ProjectDir`"" -ForegroundColor Cyan
Write-Host "  python main.py" -ForegroundColor Cyan
