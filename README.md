# 🛡️ Linuxtips Action Verify — Docker & Terraform Security Scanner

GitHub Action (Composite) para verificação automatizada de **lint**, **más configurações (IaC)** e **vulnerabilidades (`HIGH` / `CRITICAL`)** em repositórios com **Docker** e **Terraform (AWS)**.

Ao identificar problemas, a Action **abre Issues automaticamente** no próprio repositório com todos os detalhes da falha e **reprova o job de CI** para impedir que código vulnerável avance para produção.

---

## ✨ Funcionalidades

- **Hadolint:** Analisa boas práticas e lint no `Dockerfile`.
- **Trivy Image:** Faz o build da imagem Docker e escaneia vulnerabilidades `HIGH` e `CRITICAL` que possuem correção disponível (`--ignore-unfixed`).
- **Terrascan:** Detecta automaticamente qualquer pasta/subpasta com arquivos `*.tf` e valida políticas de segurança AWS.
- **Trivy Config:** Analisa *misconfigurations* `HIGH` e `CRITICAL` nos módulos e recursos Terraform.
- **Gestão Inteligente de Issues (sem duplicação):**
  - Consulta todas as issues existentes em cache antes de abrir novas.
  - Se a issue já estiver **aberta**, não cria duplicata.
  - Se a issue tiver sido **fechada** mas a vulnerabilidade continuar no código, **reabre a issue automaticamente**.
  - Possui controle de cadência e *retry* automático (`Retry-After`) para respeitar os limites da API do GitHub.
- **Security Gate:** Falha o pipeline ao final (`exit 1`) sempre que houver vulnerabilidades pendentes.
- **Execução condicional:** Se o repositório não tiver `Dockerfile` ou não tiver arquivos `.tf`, a etapa correspondente é ignorada automaticamente sem erro.

---

## 🔐 Permissões Necessárias

Para que a Action consiga fazer o checkout do código, criar as *labels* e abrir/reabrir *issues* no seu repositório, configure o bloco `permissions` no seu workflow:

```yaml
permissions:
  contents: read
  issues: write
```

> **Dica:** Verifique também em **Settings → General → Features** do repositório consumidor se a opção **Issues** está habilitada.

---

## ⚙️ Inputs

| Input | Descrição | Obrigatório | Padrão (`default`) |
| :--- | :--- | :---: | :---: |
| `docker-context` | Caminho relativo dentro do repositório onde está o `Dockerfile` (ex.: `.` para a raiz ou `app` para `app/Dockerfile`). | Não | `.` |

*(Para **Terraform**, não é necessário informar o caminho: a Action localiza automaticamente todos os diretórios com arquivos `.tf` no repositório.)*

---

## 🚀 Como Usar

### 1. Uso padrão em `push` e `pull_request`

Crie um arquivo `.github/workflows/security-scan.yml` no seu projeto:

```yaml
name: Security Scan

on:
  push:
    branches: [ "main" ]
  pull_request:
    branches: [ "main" ]

permissions:
  contents: read
  issues: write

jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - name: Executar Scan de Docker e Terraform
        uses: wesleymlopes/linuxtips-action-verify@v1
        with:
          docker-context: "app" # Use "." (ou omita) se o Dockerfile estiver na raiz
```

### 2. Execução manual (`workflow_dispatch`) escolhendo a pasta do `Dockerfile`

```yaml
name: Scan Manual

on:
  workflow_dispatch:
    inputs:
      docker-context:
        description: "Diretório onde está o Dockerfile"
        type: string
        default: "app"

permissions:
  contents: read
  issues: write

jobs:
  call-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: wesleymlopes/linuxtips-action-verify@v1
        with:
          docker-context: ${{ inputs.docker-context }}
```

---

## 🏷️ Labels e Padrão das Issues Criadas

A Action cria automaticamente as labels abaixo no repositório (caso ainda não existam) e organiza os apontamentos por ferramenta:

| Ferramenta | Alvo | Label Criada | Formato do Título da Issue |
| :--- | :--- | :--- | :--- |
| **Hadolint** | `Dockerfile` | `lint` | `Hadolint [<CÓDIGO>] <Mensagem>` |
| **Trivy Image** | Imagem Docker | `docker-security` | `Trivy Image [<SEVERIDADE>]: <CVE> em <Pacote>` |
| **Terrascan** | Terraform (`.tf`) | `terraform-security` | `Terrascan [<SEVERIDADE>] <Regra>` |
| **Trivy Config** | Terraform (`.tf`) | `terraform-security` | `Trivy Config [<SEVERIDADE>]: <ID>` |

---

## 🔄 Fluxo de Correção Recomendado

1. A pipeline roda, encontra vulnerabilidades, **abre as Issues** e **falha o job**.
2. O time corrige o `Dockerfile` e/ou os arquivos `.tf`.
3. Ao corrigir um problema, **feche a Issue correspondente** no GitHub.
4. Na próxima execução:
   - Se o problema foi realmente corrigido, a Issue permanece fechada.
   - Se o problema ainda existir, a Action **reabre a Issue** e falha o job novamente.
   - Quando **nenhuma** vulnerabilidade for detectada, o job finaliza com sucesso (`Nenhum problema pendente`).

---

## 🛠️ Requisitos do Runner

- Compatível com runners Linux baseados em Debian/Ubuntu (ex.: `runs-on: ubuntu-latest`) com Docker pré-instalado.
- As ferramentas (`hadolint`, `trivy`, `terrascan`, `jq`) são instaladas automaticamente durante a execução da Action.
