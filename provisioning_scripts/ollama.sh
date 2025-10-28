#!/usr/bin/env bash
set -euo pipefail

# -------- Конфиг через ENV (есть дефолты) --------
: "${OLLAMA_MODEL:=qwen3:14b}"
: "${OLLAMA_ARGS:=--keepalive 1h}"
: "${OLLAMA_HOST:=127.0.0.1:11434}"      # важно: только локальный лупбэк
: "${CLOUDFLARED_TOKEN:=}"               # если пусто — используем Quick Tunnel
: "${SETUP_JUPYTER:=0}"                  # игнорим Jupyter полностью

log() { echo "[provision] $*"; }

export DEBIAN_FRONTEND=noninteractive

log "Обновляем пакеты и ставим зависимости…"
apt-get update -y
apt-get install -y --no-install-recommends \
  curl ca-certificates gnupg lsb-release openssh-server supervisor

# -------- Устанавливаем Ollama --------
if ! command -v ollama >/dev/null 2>&1; then
  log "Ставим Ollama…"
  curl -fsSL https://ollama.com/install.sh | sh
fi

# -------- Устанавливаем cloudflared --------
if ! command -v cloudflared >/dev/null 2>&1; then
  log "Ставим cloudflared…"
  # официальный репозиторий Cloudflare
  mkdir -p /usr/share/keyrings
  curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg \
    | gpg --dearmor -o /usr/share/keyrings/cloudflare.gpg
  echo "deb [signed-by=/usr/share/keyrings/cloudflare.gpg] http://pkg.cloudflare.com/ buster main" \
    > /etc/apt/sources.list.d/cloudflare.list
  apt-get update -y
  apt-get install -y cloudflared
fi

# -------- Конфиги supervisord --------
mkdir -p /etc/supervisor/conf.d /var/log/supervisor

# Ollama как сервис (слушает только 127.0.0.1:11434)
cat >/etc/supervisor/conf.d/ollama.conf <<'EOF'
[program:ollama]
command=/bin/bash -lc "OLLAMA_HOST=${OLLAMA_HOST} ollama serve"
autostart=true
autorestart=true
stdout_logfile=/var/log/ollama.log
stderr_logfile=/var/log/ollama.err
EOF

# Cloudflared: Named Tunnel с токеном ИЛИ Quick Tunnel
if [[ -n "${CLOUDFLARED_TOKEN}" ]]; then
  cat >/etc/supervisor/conf.d/cloudflared.conf <<EOF
[program:cloudflared]
command=/usr/bin/cloudflared tunnel --no-autoupdate run --token ${CLOUDFLARED_TOKEN}
autostart=true
autorestart=true
stdout_logfile=/var/log/cloudflared.log
stderr_logfile=/var/log/cloudflared.err
EOF
else
  # Quick Tunnel к локальному Ollama
  cat >/etc/supervisor/conf.d/cloudflared.conf <<'EOF'
[program:cloudflared]
command=/usr/bin/cloudflared tunnel --no-autoupdate --url http://127.0.0.1:11434
autostart=true
autorestart=true
stdout_logfile=/var/log/cloudflared.log
stderr_logfile=/var/log/cloudflared.err
EOF
fi

# SSHD (на случай, если базовый образ не поднял его сам)
mkdir -p /run/sshd
cat >/etc/supervisor/conf.d/sshd.conf <<'EOF'
[program:sshd]
command=/usr/sbin/sshd -D
autostart=true
autorestart=true
stdout_logfile=/var/log/sshd.log
stderr_logfile=/var/log/sshd.err
EOF

# -------- Стартуем supervisor --------
log "Запускаем supervisor…"
if ! pgrep -x supervisord >/dev/null 2>&1; then
  /usr/bin/supervisord -c /etc/supervisor/supervisord.conf
else
  supervisorctl reread && supervisorctl update
fi

# -------- Предзагрузка модели (не блокирует запуск) --------
# можно убрать, если не нужно
( sleep 5; OLLAMA_HOST="${OLLAMA_HOST}" ollama pull "${OLLAMA_MODEL}" ) \
  >> /var/log/ollama-prepull.log 2>&1 &

# Подсказываем, где смотреть URL
log "Логи cloudflared: /var/log/cloudflared.log"
log "Если Quick Tunnel, URL появится в этих логах (строки с 'trycloudflare.com')."
log "Ollama слушает на ${OLLAMA_HOST} (локально)."
