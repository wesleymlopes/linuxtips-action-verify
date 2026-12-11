#!/usr/bin/env bash
set -euo pipefail

REPO="${GITHUB_REPOSITORY}"
API_ROOT="https://api.github.com/repos/${REPO}"
AUTH="Authorization: Bearer ${GITHUB_TOKEN}"

ISSUES_CACHE="/tmp/gh_issues_cache.jsonl"
ISSUES_CACHE_READY="/tmp/gh_issues_cache.ready"
LABELS_CACHE="/tmp/gh_labels_cache.txt"
LABELS_CACHE_READY="/tmp/gh_labels_cache.ready"
REOPENED_CACHE="/tmp/gh_issues_reopened.txt"
CREATED_COUNT_FILE="/tmp/gh_issues_created.count"
LIMIT_WARNED_FILE="/tmp/gh_issues_limit.warned"
MAX_NEW_ISSUES="${MAX_NEW_ISSUES:-25}"

init_labels_cache() {
  if [[ -f "$LABELS_CACHE_READY" ]]; then
    return 0
  fi
  : > "$LABELS_CACHE"

  local resp
  resp=$(curl -sS --retry 3 --retry-delay 1 -H "$AUTH" "${API_ROOT}/labels?per_page=100" || echo "")
  if [[ -n "$resp" ]] && jq -e 'type == "array"' >/dev/null 2>&1 <<<"$resp"; then
    jq -r '.[].name' <<<"$resp" > "$LABELS_CACHE"
  else
    echo "::warning::Não foi possível carregar o cache de labels da API do GitHub." >&2
  fi
  touch "$LABELS_CACHE_READY"
}

init_issues_cache() {
  if [[ -f "$ISSUES_CACHE_READY" ]]; then
    return 0
  fi
  : > "$ISSUES_CACHE"

  local page=1
  while :; do
    local page_json count
    page_json=$(curl -sS --retry 3 --retry-delay 1 -H "$AUTH" \
      "${API_ROOT}/issues?state=all&per_page=100&page=${page}" || echo "")

    # Garante que o retorno é um JSON array válido (evita erro de JSON truncado e loop infinito)
    if [[ -z "$page_json" ]] || ! jq -e 'type == "array"' >/dev/null 2>&1 <<<"$page_json"; then
      echo "::warning::Resposta inválida ou limite da API ao listar issues (página ${page}). Interrompendo paginação." >&2
      break
    fi

    count=$(jq 'length' <<<"$page_json")
    if (( count == 0 )); then
      break
    fi

    jq -c '.[] | {number, state, title}' <<<"$page_json" >> "$ISSUES_CACHE"

    # Se retornou menos de 100 itens, já chegou na última página
    if (( count < 100 )); then
      break
    fi
    page=$((page + 1))
  done

  touch "$ISSUES_CACHE_READY"
}

ensure_label() { # Validar se a label já existe (usando cache local)
  local label="$1" color="$2"
  init_labels_cache

  if ! grep -Fxq "$label" "$LABELS_CACHE" 2>/dev/null; then
    curl -sS --retry 2 -X POST -H "$AUTH" -H "Content-Type: application/json" \
         -d "{\"name\":\"${label}\",\"color\":\"${color}\"}" \
         "${API_ROOT}/labels" >/dev/null || true
    echo "$label" >> "$LABELS_CACHE"
  fi
}

mark_problem() { # Marca problema encontrado para falhar o job no final
  touch "$GITHUB_WORKSPACE/issues_found.flag"
}

create_issue() { # Cria issues respeitando limite por execução para evitar bloqueio de Rate Limit
  local title="$1" body="$2" label="$3"
  mark_problem
  init_issues_cache

  local created=0
  if [[ -f "$CREATED_COUNT_FILE" ]]; then
    created=$(<"$CREATED_COUNT_FILE")
  fi

  if (( created >= MAX_NEW_ISSUES )); then
    if [[ ! -f "$LIMIT_WARNED_FILE" ]]; then
      echo "::warning::Limite de ${MAX_NEW_ISSUES} novas issues por execução atingido para evitar Rate Limit do GitHub." >&2
      touch "$LIMIT_WARNED_FILE"
    fi
    return 0
  fi

  ensure_label "$label" "f14aad"

  local http_code new_num
  http_code=$(jq -n --arg t "$title" --arg b "$body" --argjson lbls "[\"$label\"]" \
     '{title:$t,body:$b,labels:$lbls}' \
     | curl -sS -o /tmp/gh_create_resp.json -w "%{http_code}" \
            -X POST -H "$AUTH" -H "Content-Type: application/json" \
            -d @- "${API_ROOT}/issues" || echo "000")

  if [[ "$http_code" == "201" ]]; then
    new_num=$(jq -r '.number // empty' /tmp/gh_create_resp.json 2>/dev/null || true)
    if [[ -n "$new_num" ]]; then
      jq -cn --argjson n "$new_num" --arg t "$title" '{number:$n, state:"open", title:$t}' >> "$ISSUES_CACHE"
    fi
    created=$((created + 1))
    echo "$created" > "$CREATED_COUNT_FILE"
    sleep 0.5
  elif [[ "$http_code" == "403" || "$http_code" == "429" ]]; then
    echo "::warning::Rate limit da API do GitHub atingido (HTTP ${http_code}). Pausando criação de novas issues nesta execução." >&2
    echo "$MAX_NEW_ISSUES" > "$CREATED_COUNT_FILE"
    touch "$LIMIT_WARNED_FILE"
  else
    echo "::warning::Falha ao criar issue '${title}' (HTTP ${http_code})." >&2
  fi
}

reopen_issue() { # Se o problema ainda existe, reabre a issue (evitando PATCH duplicado na mesma rodada)
  local number="$1"
  touch "$REOPENED_CACHE"
  if grep -Fxq "$number" "$REOPENED_CACHE" 2>/dev/null; then
    return 0
  fi

  curl -sS --retry 2 -X PATCH -H "$AUTH" -H "Content-Type: application/json" \
       -d '{"state":"open"}' \
       "${API_ROOT}/issues/${number}" >/dev/null || true
  echo "$number" >> "$REOPENED_CACHE"
}

find_issue() { # Procura issue no cache local carregado uma única vez
  local title="$1"
  init_issues_cache

  local match
  match=$(jq -r --arg t "$title" 'select(.title == $t) | "\(.number):\(.state)"' "$ISSUES_CACHE" 2>/dev/null | head -n1 || true)
  if [[ -n "$match" ]]; then
    echo "$match"
    return 0
  fi
  return 1
}
