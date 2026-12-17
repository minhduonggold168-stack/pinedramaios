#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"
EXAMPLE_FILE="${SCRIPT_DIR}/env.example"

echo "=== Cai dat PineVault VPS (Docker + Caddy HTTPS) ==="

if ! command -v docker >/dev/null 2>&1; then
  echo "[1/4] Dang cai dat Docker..."
  curl -fsSL https://get.docker.com | sh
  if command -v sudo >/dev/null 2>&1 && [ "$(id -u)" -ne 0 ]; then
    sudo usermod -aG docker "$USER" || true
  fi
else
  echo "[1/4] Da co Docker."
fi

COMPOSE_CMD="docker compose"
if ! docker compose version >/dev/null 2>&1; then
  echo "Loi: Can Docker Compose plugin (docker compose)." >&2
  exit 1
fi

if [ ! -f "$ENV_FILE" ]; then
  echo "[2/4] Dang tao file cau hinh ${ENV_FILE}..."
  cp "$EXAMPLE_FILE" "$ENV_FILE"

  if command -v openssl >/dev/null 2>&1; then
    SECRET=$(openssl rand -hex 32)
  else
    SECRET=$(python3 -c "import secrets; print(secrets.token_hex(32))")
  fi

  PUBLIC_IP=$(curl -fsSL --max-time 5 https://api.ipify.org || true)
  if [ -n "$PUBLIC_IP" ]; then
    SSLIP_DOMAIN="${PUBLIC_IP//./-}.sslip.io"
    PUBLIC_URL="https://${SSLIP_DOMAIN}"
  else
    SSLIP_DOMAIN=":80"
    PUBLIC_URL=""
  fi

  python3 - "$ENV_FILE" "$SECRET" "$SSLIP_DOMAIN" "$PUBLIC_URL" << 'PY'
import pathlib, sys
env_path = pathlib.Path(sys.argv[1])
secret, domain, pub_url = sys.argv[2], sys.argv[3], sys.argv[4]
text = env_path.read_text(encoding="utf-8")
text = text.replace("SESSION_SECRET=change-me-please", f"SESSION_SECRET={secret}")
text = text.replace("VAULT_DOMAIN=:80", f"VAULT_DOMAIN={domain}")
text = text.replace("PUBLIC_BASE_URL=", f"PUBLIC_BASE_URL={pub_url}")
env_path.write_text(text, encoding="utf-8")
PY
else
  echo "[2/4] Giu nguyen file ${ENV_FILE} da co."
fi

echo "[3/4] Dang mo port 80 & 443 tren firewall he dieu hanh (neu can)..."
if command -v ufw >/dev/null 2>&1; then
  if sudo ufw status 2>/dev/null | grep -q "Status: active"; then
    sudo ufw allow 80/tcp >/dev/null || true
    sudo ufw allow 443/tcp >/dev/null || true
    sudo ufw allow 443/udp >/dev/null || true
  fi
fi

echo "[4/4] Dang build va khoi dong PineVault + Caddy..."
(cd "$SCRIPT_DIR" && $COMPOSE_CMD --env-file "$ENV_FILE" up -d --build)

echo ""
echo "=== HOAN TAT! ==="
grep -E "^(VAULT_DOMAIN|PUBLIC_BASE_URL|GLOBAL_QUOTA_GB|DEFAULT_USER_QUOTA_GB)=" "$ENV_FILE" || true
echo ""
echo "Luu y quan trong neu dung Oracle Cloud Always Free:"
echo "  1) Vao Oracle Cloud Console -> Networking -> VCN -> Security List -> Add Ingress Rules cho TCP port 80 va 443 (0.0.0.0/0)."
echo "  2) Neu Ubuntu Oracle chan iptables mac dinh, chay:"
echo "     sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT"
echo "     sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT"
echo "  3) Dien RESEND_API_KEY (gui ma OTP Gmail) va/hoac GOOGLE_CLIENT_ID + GOOGLE_CLIENT_SECRET vao ${ENV_FILE}, roi chay lai:"
echo "     cd ${SCRIPT_DIR} && docker compose --env-file .env up -d"
