#!/usr/bin/env bash
set -euo pipefail
source "${GITHUB_ACTION_PATH}/scripts/functions.sh"

WORKDIR="$GITHUB_WORKSPACE"

mapfile -t TF_DIRS < <(find "$WORKDIR" -name '*.tf' -not -path '*/.terraform/*' -printf '%h\n' | sort -u)

if (( ${#TF_DIRS[@]} == 0 )); then
  echo "Nenhum arquivo .tf encontrado - pulando verificações Terraform"
  exit 0
fi

init_issues_cache
init_labels_cache

########### SCAN TERRASCAN ##############
echo "=== Iniciando Scan Terrascan ==="
: > /tmp/terrascan_all.jsonl

for tf_dir in "${TF_DIRS[@]}"; do
  echo "Escaneando diretório Terraform com Terrascan: $tf_dir"
  set +e
  terrascan scan \
    -i terraform \
    -t aws \
    --iac-dir "$tf_dir" \
    --non-recursive \
    -o json > /tmp/terrascan.json
  set -e

  if [[ -s /tmp/terrascan.json ]] && jq -e '.results.violations[]?' /tmp/terrascan.json >/dev/null 2>&1; then
    jq -c '.results.violations[]?' /tmp/terrascan.json >> /tmp/terrascan_all.jsonl
  fi
done

if [[ -s /tmp/terrascan_all.jsonl ]]; then
  ts_total=$(jq -s 'unique_by([.severity, .rule_name]) | length' /tmp/terrascan_all.jsonl)
  echo "Violações únicas encontradas pelo Terrascan: $ts_total"

  jq -sc 'unique_by([.severity, .rule_name]) | .[]' /tmp/terrascan_all.jsonl | while read -r vio; do
    rule=$(jq -r '.rule_name'      <<<"$vio")
    rid=$(jq -r '.rule_id'         <<<"$vio")
    desc=$(jq -r '.description'    <<<"$vio")
    sev=$(jq -r '.severity'        <<<"$vio")
    catg=$(jq -r '.category'       <<<"$vio")
    res=$(jq -r '.resource_type'   <<<"$vio")
    file=$(jq -r '.file'           <<<"$vio")
    line=$(jq -r '.line'           <<<"$vio")
    rec=$(jq -r '.recommendation // "N/A"' <<<"$vio")

    title="Terrascan [$sev] $rule"
    mark_problem || true

    body=$(cat <<EOF
Regra: \`$rule\` (\`$rid\`)
Descrição: $desc
Severidade: \`$sev\`
Categoria: \`$catg\`
Recurso: \`$res\`
Arquivo: \`$file\` — linha $line
Recomendação: $rec
EOF
    )
    issue_info=$(find_issue "$title" || true)
    if [[ -z "$issue_info" ]]; then
      create_issue "$title" "$body" "terraform-security" || true
    else
      num=${issue_info%%:*}
      state=${issue_info##*:}
      if [[ "$state" == "closed" ]]; then
        reopen_issue "$num" || true
      fi
    fi
  done
else
  echo "Nenhuma violação encontrada pelo Terrascan."
fi

########### SCAN TRIVY CONFIG ##############
echo "=== Iniciando Scan Trivy Config (Terraform) ==="
set +e
trivy config \
  --format json \
  --severity HIGH,CRITICAL \
  -o /tmp/trivy_tf.json \
  "$WORKDIR" || true
set -e

mis_count=$(jq '[(.Results // [])[]? | select(.Type == "terraform") | .Misconfigurations[]?] | unique_by([.Severity, .ID]) | length' /tmp/trivy_tf.json 2>/dev/null || echo 0)
echo "Misconfigurations HIGH/CRITICAL encontradas pelo Trivy Config: $mis_count"

if (( mis_count > 0 )); then
  jq -c '[(.Results // [])[]? | select(.Type == "terraform") | .Target as $target | .Misconfigurations[]? | . + {_target: $target}] | unique_by([.Severity, .ID]) | .[]' /tmp/trivy_tf.json | while read -r mis; do
    id=$(jq -r '.ID'             <<<"$mis")
    title_rule=$(jq -r '((.Title // .Description // "Sem descrição") | split("\n")[0])' <<<"$mis")
    sev=$(jq -r '.Severity'      <<<"$mis")
    rec=$(jq -r '.Resolution // "N/A"' <<<"$mis")
    file=$(jq -r '._target // .Target // "N/A"' <<<"$mis")
    line=$(jq -r '.CauseMetadata.StartLine // .Line // "N/A"' <<<"$mis")
    url=$(jq -r '.PrimaryURL // (.References[0] // "")' <<<"$mis")

    title="Trivy Config [$sev]: $id"
    mark_problem || true

    body=$(cat <<EOF
ID: \`$id\`
Título: $title_rule
Severidade: \`$sev\`
Arquivo: \`$file\` — linha $line
Recomendação: $rec
Link: $url
EOF
    )
    issue_info=$(find_issue "$title" || true)
    if [[ -z "$issue_info" ]]; then
      create_issue "$title" "$body" "terraform-security" || true
    else
      num=${issue_info%%:*}
      state=${issue_info##*:}
      if [[ "$state" == "closed" ]]; then
        reopen_issue "$num" || true
      fi
    fi
  done
else
  echo "Nenhum problema HIGH/CRITICAL de Terraform encontrado pelo Trivy Config."
fi
