FROM python:3.12-slim

RUN useradd --create-home --uid 1000 pinevault \
    && mkdir -p /app /data \
    && chown -R pinevault:pinevault /app /data

WORKDIR /app

COPY --chown=pinevault:pinevault scripts/vault_dev_server.py ./scripts/vault_dev_server.py
COPY --chown=pinevault:pinevault vault-worker/migrations/0001_init.sql ./vault-worker/migrations/0001_init.sql
COPY --chown=pinevault:pinevault vault-worker/src/ui.js ./vault-worker/src/ui.js

USER pinevault

ENV HOST=0.0.0.0 \
    PORT=8090 \
    STORAGE_DIR=/data \
    ALLOW_DEV_OTP_PREVIEW=false \
    PYTHONUNBUFFERED=1

EXPOSE 8090

HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8090/api/health', timeout=3)"

CMD ["python", "scripts/vault_dev_server.py"]
