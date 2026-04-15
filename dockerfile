FROM ubuntu:24.04

LABEL description="OpenCode AI + AWS Bedrock Bearer Token | NVM configurable via .env"

ARG NVM_VERSION=0.40.2
ARG NODE_ALIAS=lts/iron

ENV DEBIAN_FRONTEND=noninteractive
ENV NVM_DIR=/home/devuser/.nvm
ENV NODE_ALIAS=${NODE_ALIAS}
ENV NVM_VERSION=${NVM_VERSION}

RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates git openssh-client bash \
    && rm -rf /var/lib/apt/lists/*

RUN useradd -m -s /bin/bash devuser \
    && mkdir -p /workspace \
    && chown devuser:devuser /workspace

USER devuser
WORKDIR /home/devuser

RUN curl -o- \
    https://raw.githubusercontent.com/nvm-sh/nvm/v${NVM_VERSION}/install.sh \
    | bash

RUN bash -c "\
    source $NVM_DIR/nvm.sh && \
    nvm install ${NODE_ALIAS} && \
    nvm alias default ${NODE_ALIAS} && \
    nvm use default && \
    node --version && npm --version"

RUN bash -c "source $NVM_DIR/nvm.sh && npm install -g opencode-ai"

WORKDIR /workspace

ENTRYPOINT ["bash", "-c", "source $NVM_DIR/nvm.sh && exec \"$@\"", "--"]
CMD ["opencode"]