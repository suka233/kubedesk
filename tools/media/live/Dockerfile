ARG CLI_IMAGE=kubedesk-live-cli:local
FROM ${CLI_IMAGE} AS desktop-cli

FROM node:24-bookworm-slim
ENV DISPLAY=:99 \
    PLAYWRIGHT_BROWSERS_PATH=/opt/playwright
WORKDIR /media
COPY tools/media/package.json tools/media/package-lock.json ./
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        chromium-headless-shell ffmpeg fluxbox fonts-noto-cjk libasound2 libdav1d6 libvpx7 \
        python3 python3-tk x11-utils x11-xserver-utils xterm xvfb \
    && rm -rf /var/lib/apt/lists/*
RUN npm ci --omit=optional && npx playwright install ffmpeg
ENV PYTHONPATH=/media
COPY --from=desktop-cli /usr/local/bin/kubedesk /usr/local/bin/
COPY --from=desktop-cli /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
COPY tools/media/compose.py tools/media/encode.py tools/media/scene.py ./
COPY tools/media/scenes/live-remote.json ./scenes/
COPY tools/media/live ./live
ENTRYPOINT ["python3", "-u", "live/studio.py"]
