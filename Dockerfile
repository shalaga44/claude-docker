FROM node:22-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
      git ca-certificates curl ripgrep jq less procps openssh-client \
      python3 python3-pip python3-venv python-is-python3 \
    && rm -rf /var/lib/apt/lists/*

RUN npm install -g @anthropic-ai/claude-code

ENV PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright
COPY setup.sh /tmp/setup.sh
RUN mkdir -p /opt/ms-playwright \
    && if [ -s /tmp/setup.sh ]; then apt-get update && DEBIAN_FRONTEND=noninteractive bash -eux /tmp/setup.sh; fi \
    && chmod -R a+rX /opt/ms-playwright \
    && rm -rf /var/lib/apt/lists/* /tmp/setup.sh

ARG UID=1000
ARG GID=1000
RUN set -eux; \
    (getent group "${GID}" || groupadd -g "${GID}" claude); \
    (getent passwd "${UID}" && userdel -r "$(getent passwd "${UID}" | cut -d: -f1)" || true); \
    useradd -m -u "${UID}" -g "${GID}" -s /bin/bash claude; \
    mkdir -p /workspace /home/claude/.claude-config; \
    chown -R "${UID}:${GID}" /workspace /home/claude

USER claude
WORKDIR /workspace

ENV CLAUDE_CONFIG_DIR=/home/claude/.claude-config
ENV DISABLE_AUTOUPDATER=1

ENTRYPOINT ["claude"]
