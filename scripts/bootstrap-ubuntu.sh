#!/usr/bin/env bash
set -euo pipefail

# Bootstrap script for domestic China Ubuntu 24.04 cloud VMs (Aliyun / JD Cloud).
# Installs Docker Engine + Compose v2 from Aliyun APT mirror, creates a non-root
# deploy user, prepares /opt/vthread-llm-gateway, and locks down UFW.

DEPLOY_USER="${DEPLOY_USER:-deploy}"
DEPLOY_DIR="${DEPLOY_DIR:-/opt/vthread-llm-gateway}"

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run this script as root (e.g. sudo bash scripts/bootstrap-ubuntu.sh)." >&2
  exit 1
fi

echo "[1/5] Ensuring deploy user '${DEPLOY_USER}' exists..."
if ! id "$DEPLOY_USER" >/dev/null 2>&1; then
  adduser --disabled-password --gecos "" "$DEPLOY_USER"
fi
usermod -aG sudo "$DEPLOY_USER"
mkdir -p "/home/${DEPLOY_USER}/.ssh"
chmod 700 "/home/${DEPLOY_USER}/.ssh"
chown -R "${DEPLOY_USER}:${DEPLOY_USER}" "/home/${DEPLOY_USER}/.ssh"

echo "[2/5] Installing prerequisite packages..."
apt-get update
apt-get install -y ca-certificates curl gnupg git jq ufw

echo "[3/5] Installing Docker Engine & Compose plugin via Aliyun mirror..."
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://mirrors.aliyun.com/docker-ce/linux/ubuntu/gpg | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg

CODENAME="$(. /etc/os-release && echo "${VERSION_CODENAME}")"
ARCH="$(dpkg --print-architecture)"
echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.gpg] https://mirrors.aliyun.com/docker-ce/linux/ubuntu ${CODENAME} stable" \
  > /etc/apt/sources.list.d/docker.list

apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker
usermod -aG docker "$DEPLOY_USER"

echo "[4/5] Creating deployment directory '${DEPLOY_DIR}'..."
mkdir -p "${DEPLOY_DIR}/docker" "${DEPLOY_DIR}/scripts"
chown -R "${DEPLOY_USER}:${DEPLOY_USER}" "$DEPLOY_DIR"

echo "[5/5] Configuring UFW firewall (SSH/HTTP/HTTPS only)..."
# NEVER open 8080, 8081, 6379, 9090, 3000, 8090, or 8091 to the public internet.
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

cat <<EOF

Bootstrap completed.

Next manual steps (do NOT skip):
  1. Add your CI/local Ed25519 public key to /home/${DEPLOY_USER}/.ssh/authorized_keys
     (chmod 600 and chown ${DEPLOY_USER}:${DEPLOY_USER}).
  2. Verify SSH key login works as '${DEPLOY_USER}' in a NEW terminal session.
  3. Only after verifying key login, harden /etc/ssh/sshd_config:
       PermitRootLogin no
       PasswordAuthentication no
     and run: systemctl reload ssh
  4. In your cloud provider Security Group, allow ONLY TCP 22, 80, and 443.
     NEVER expose 8080, 8081, 6379, 9090, 3000, 8090, or 8091.
  5. Create ${DEPLOY_DIR}/.env from .env.example (especially if using Aliyun ACR
     mirrors for redis/prometheus/grafana via the "Sync Base Images" workflow).
EOF
