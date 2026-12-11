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

create_issue() { # Cria todas as issues com intervalo de 1s e retry automático caso bata em Rate Limit
  local title="$1" body="$2" label="$3"
  mark_problem
  init_issues_cache
  ensure_label "$label" "f14aad"

  local payload attempt http_code new_num retry_after
  payload=$(jq -n --arg t "$title" --arg b "$body" --argjson lbls "[\"$label\"]" \
     '{title:$t,body:$b,labels:$lbls}')

  for attempt in 1 2 3; do
    : > /tmp/gh_create_headers.txt
    http_code=$(curl -sS -D /tmp/gh_create_headers.txt -o /tmp/gh_create_resp.json -w "%{http_code}" \
      -X POST -H "$AUTH" -H "Content-Type: application/json" \
      -d "$payload" "${API_ROOT}/issues" || echo "000")

    if [[ "$http_code" == "201" ]]; then
      new_num=$(jq -r '.number // empty' /tmp/gh_create_resp.json 2>/dev/null || true)
      if [[ -n "$new_num" ]]; then
        jq -cn --argjson n "$new_num" --arg t "$title" '{number:$n, state:"open", title:$t}' >> "$ISSUES_CACHE"
        echo "Issue #${new_num} criada: ${title}"
      fi
      # Pausa de 1s recomendada pela doc oficial do GitHub para permitir criar todas sem bloqueio
      sleep 1
      return 0
    elif [[ "$http_code" == "403" || "$http_code" == "429" ]]; then
      retry_after=$(awk 'tolower($1) == "retry-after:" { gsub(/\r/, "", $2); print $2 }' /tmp/gh_create_headers.txt | tail -n1)
      retry_after="${retry_after:-65}"
      echo "::warning::Secondary Rate Limit do GitHub (HTTP ${http_code}). Aguardando ${retry_after}s para continuar criando todas as issues (tentativa ${attempt}/3)..." >&2
      sleep "$retry_after"
    else
      echo "::warning::Falha ao criar issue '${title}' (HTTP ${http_code}, tentativa ${attempt}/3)." >&2
      sleep 2
    fi
  done
}

reopen_issue() { # Se o problema ainda existe, reabre a issue (evitando PATCH duplicado na mesma rodada)
  local number="$1"
  touch "$REOPENED_CACHE"
  if grep -Fxq "$number" "$REOPENED_CACHE" 2>/dev/null; then
    return 0
  fi

  curl -sS --retry 3 -X PATCH -H "$AUTH" -H "Content-Type: application/json" \
       -d '{"state":"open"}' \
       "${API_ROOT}/issues/${number}" >/dev/null || true
  echo "$number" >> "$REOPENED_CACHE"
  echo "Issue #${number} reaberta."
  sleep 0.5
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
