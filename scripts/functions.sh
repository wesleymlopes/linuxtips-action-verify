
#!/usr/bin/env bash
set -euo pipefail

REPO="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY não definido}"
TOKEN="${GITHUB_TOKEN:?GITHUB_TOKEN não definido}"
API_ROOT="https://api.github.com/repos/${REPO}"

REPORT_FLAG="$GITHUB_WORKSPACE/issues_found.flag"

AUTH="Authorization: Bearer ${TOKEN}"
API_HEADERS=(
  -H "$AUTH"
  -H "Accept: application/vnd.github+json"
  -H "X-GitHub-Api-Version: 2022-11-28"
)

# Garante que a label exista
ensure_label() {
  local label="$1"
  local color="$2"
  local encoded_label status response

  encoded_label=$(jq -nr --arg value "$label" '$value | @uri')

  status=$(curl -sS -o /dev/null -w "%{http_code}" \
    "${API_HEADERS[@]}" \
    "${API_ROOT}/labels/${encoded_label}")

  if [[ "$status" == "200" ]]; then
    echo "Label existente: $label"
    return 0
  fi

  if [[ "$status" != "404" ]]; then
    echo "Erro ao consultar label: HTTP $status" >&2
    return 1
  fi

  response=$(jq -n \
    --arg name "$label" \
    --arg color "$color" \
    '{name:$name,color:$color,description:"Criada automaticamente pela Action Verify"}')

  curl -fsS -X POST \
    "${API_HEADERS[@]}" \
    -H "Content-Type: application/json" \
    -d "$response" \
    "${API_ROOT}/labels" >/dev/null

  echo "Label criada: $label"
}

# Marca que foram encontrados problemas
mark_problem() {
  touch "$REPORT_FLAG"
}

# Procura Issue pelo título em todas as páginas
find_issue() {
  local title="$1"
  local page=1
  local page_json match count

  while true; do
    page_json=$(curl -fsS \
      "${API_HEADERS[@]}" \
      "${API_ROOT}/issues?state=all&per_page=100&page=${page}")

    if ! jq -e 'type == "array"' >/dev/null <<< "$page_json"; then
      echo "Resposta inesperada da API ao consultar Issues." >&2
      return 1
    fi

    match=$(jq -r --arg title "$title" '
      .[]
      | select(.title == $title and .pull_request == null)
      | "\(.number):\(.state)"
    ' <<< "$page_json" | head -n 1)

    if [[ -n "$match" ]]; then
      echo "$match"
      return 0
    fi

    count=$(jq 'length' <<< "$page_json")

    [[ "$count" -lt 100 ]] && break

    page=$((page + 1))
  done

  return 1
}

# Reabre uma Issue fechada
reopen_issue() {
  local number="$1"

  curl -fsS -X PATCH \
    "${API_HEADERS[@]}" \
    -H "Content-Type: application/json" \
    -d '{"state":"open"}' \
    "${API_ROOT}/issues/${number}" >/dev/null

  echo "Issue #$number reaberta."
}

# Cria ou atualiza uma Issue
create_issue() {
  local title="$1"
  local body="$2"
  local label="$3"
  local existing number state payload

  ensure_label "$label" "f14aad"

  if existing=$(find_issue "$title"); then

    number="${existing%%:*}"
    state="${existing##*:}"

    echo "Issue existente encontrada: #$number"

    if [[ "$state" == "closed" ]]; then
      reopen_issue "$number"
    fi

    # Atualiza o conteúdo da Issue existente
    payload=$(jq -n \
      --arg body "$body" \
      --arg label "$label" \
      '{body:$body,labels:[$label]}')

    curl -fsS -X PATCH \
      "${API_HEADERS[@]}" \
      -H "Content-Type: application/json" \
      -d "$payload" \
      "${API_ROOT}/issues/${number}" >/dev/null

    echo "Issue #$number atualizada."

  else

    payload=$(jq -n \
      --arg title "$title" \
      --arg body "$body" \
      --arg label "$label" \
      '{title:$title,body:$body,labels:[$label]}')

    response=$(curl -fsS -X POST \
      "${API_HEADERS[@]}" \
      -H "Content-Type: application/json" \
      -d "$payload" \
      "${API_ROOT}/issues")

    number=$(jq -r '.number' <<< "$response")

    echo "Issue criada: #$number"
  fi

  mark_problem
}
