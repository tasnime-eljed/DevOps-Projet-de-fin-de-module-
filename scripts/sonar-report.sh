#!/usr/bin/env bash
# =====================================================================
#  Rapport qualite SonarQube (CI et poste local)
#   - lit, pour chaque projet analyse, le Quality Gate et les mesures
#     principales via l'API web de SonarQube ;
#   - ecrit un tableau Markdown dans sonar-report.md (et dans le resume
#     du job GitHub Actions si GITHUB_STEP_SUMMARY existe) ;
#   - echoue (code 1) si un projet a au moins une VULNERABILITE ou si
#     son Quality Gate est en echec.
#
#  Variables : SONAR_HOST_URL (defaut http://localhost:9000), SONAR_TOKEN
#  Usage     : bash scripts/sonar-report.sh projet1 projet2 ...
# =====================================================================
set -euo pipefail

HOST="${SONAR_HOST_URL:-http://localhost:9000}"
: "${SONAR_TOKEN:?SONAR_TOKEN manquant}"
OUT="${SONAR_REPORT_FILE:-sonar-report.md}"
METRICS="ncloc,bugs,vulnerabilities,security_hotspots,code_smells,coverage,duplicated_lines_density,reliability_rating,security_rating,sqale_rating"

api() { curl -fsS -u "$SONAR_TOKEN:" "$HOST/api/$1"; }
rating() { case "${1%.*}" in 1) echo A;; 2) echo B;; 3) echo C;; 4) echo D;; 5) echo E;; *) echo "-";; esac; }

{
  echo "## Rapport qualite SonarQube"
  echo
  echo "| Projet | Quality Gate | Lignes | Bugs | Vulnerabilites | Security Hotspots | Code smells | Couverture | Duplication | Fiabilite | Securite | Maintenabilite |"
  echo "|---|---|---|---|---|---|---|---|---|---|---|---|"
} > "$OUT"

status=0
for project in "$@"; do
  gate=$(api "qualitygates/project_status?projectKey=$project" | jq -r '.projectStatus.status')
  m=$(api "measures/component?component=$project&metricKeys=$METRICS" \
      | jq -r '[.component.measures[] | {(.metric): .value}] | add')
  v() { echo "$m" | jq -r --arg k "$1" '.[$k] // "-"'; }

  vulns=$(v vulnerabilities)
  cov=$(v coverage); [ "$cov" != "-" ] && cov="$cov %"
  dup=$(v duplicated_lines_density); [ "$dup" != "-" ] && dup="$dup %"

  echo "| $project | $gate | $(v ncloc) | $(v bugs) | $vulns | $(v security_hotspots) | $(v code_smells) | $cov | $dup | $(rating "$(v reliability_rating)") | $(rating "$(v security_rating)") | $(rating "$(v sqale_rating)") |" >> "$OUT"

  if [ "$gate" = "ERROR" ]; then echo "::error::$project : Quality Gate en echec"; status=1; fi
  if [ "$vulns" != "-" ] && [ "$vulns" -gt 0 ]; then echo "::error::$project : $vulns vulnerabilite(s) SonarQube"; status=1; fi
done

{
  echo
  echo "Regle de blocage : le pipeline echoue si un projet a une vulnerabilite ou un Quality Gate en echec."
} >> "$OUT"

cat "$OUT"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$OUT" >> "$GITHUB_STEP_SUMMARY"
exit $status
