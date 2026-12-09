FROM python:3.15-slim

# Android SDK versions; override with build args to match a project's compileSdk and build tools.
ARG ANDROID_CMDLINE_TOOLS_BUILD=16111833
ARG ANDROID_CMDLINE_TOOLS_SHA1=e025545c62a8e64c7559119566a569fb1dec5f60
ARG ANDROID_PLATFORM=android-37.0
ARG ANDROID_BUILD_TOOLS=37.0.0

ENV DEBIAN_FRONTEND=noninteractive
ENV JAVA_HOME=/usr/lib/jvm/java-25-openjdk
ENV ANDROID_HOME=/opt/android-sdk
ENV ANDROID_SDK_ROOT=/opt/android-sdk
# Shared browser cache and global module lookup so Playwright works outside a project.
ENV PLAYWRIGHT_BROWSERS_PATH=/ms-playwright
ENV NODE_PATH=/usr/lib/node_modules
ENV PATH="${JAVA_HOME}/bin:${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}"

RUN mkdir -p /usr/share/man/man1 \
    && apt-get update \
    && apt-get install --yes --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        dbus \
        git \
        gnome-keyring \
        gnupg \
        jq \
        libsecret-1-0 \
        libsecret-tools \
        openjdk-25-jdk-headless \
        unzip \
        wget \
    && ln -s "/usr/lib/jvm/java-25-openjdk-$(dpkg --print-architecture)" /usr/lib/jvm/java-25-openjdk \
    && install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list \
    && curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get update \
    && apt-get install --yes --no-install-recommends nodejs gh \
    && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm install --global playwright \
    && playwright install-deps chromium \
    && curl -fsSL https://gh.io/copilot-install | bash \
    && groupadd --gid 1000 vscode \
    && useradd --uid 1000 --gid vscode --create-home --shell /bin/bash vscode \
    && install -d -o vscode -g vscode -m 0755 /home/vscode/.local /home/vscode/.local/bin /home/vscode/.local/share \
    && install -d -o vscode -g vscode -m 0700 /home/vscode/.local/share/keyrings \
    && install -d -o vscode -g vscode -m 0700 /home/vscode/.claude \
    && install -d -o vscode -g vscode -m 0755 /home/vscode/.config \
    && install -d -o vscode -g vscode -m 0700 /home/vscode/.config/gh \
    && install -d -o vscode -g vscode -m 0755 /opt/android-sdk \
    && install -d -o vscode -g vscode -m 0755 /ms-playwright \
    && rm -rf /var/lib/apt/lists/*

COPY .devcontainer/keyring-entrypoint.sh /usr/local/bin/keyring-entrypoint
RUN chmod 0755 /usr/local/bin/keyring-entrypoint

# System-wide, so ~/.gitconfig stays free for user settings such as the gh credential helper.
COPY --chmod=0644 .devcontainer/gitconfig /etc/gitconfig

ENTRYPOINT ["/usr/local/bin/keyring-entrypoint"]

# Shadows the SDK's android launcher so the Android CLI never collects usage metrics;
# sdkmanager, which delegates to the Android CLI, uses it through ANDROID_CLI_BIN.
COPY --chmod=0755 .devcontainer/android-no-metrics.sh /usr/local/lib/android-no-metrics/android
ENV PATH="/usr/local/lib/android-no-metrics:${PATH}"
ENV ANDROID_CLI_BIN=/usr/local/lib/android-no-metrics/android

USER vscode
RUN curl -fsSL https://claude.ai/install.sh | bash
ENV PATH="/home/vscode/.local/bin:${PATH}"

# Downloaded as vscode so projects pinning another Playwright version can add their browsers.
RUN playwright install chromium

# Installed as vscode so Gradle can add SDK components the project requests.
RUN curl -fsSL -o /tmp/cmdline-tools.zip "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_BUILD}_latest.zip" \
    && echo "${ANDROID_CMDLINE_TOOLS_SHA1}  /tmp/cmdline-tools.zip" | sha1sum --check --strict - \
    && unzip -q /tmp/cmdline-tools.zip -d /tmp/cmdline-tools \
    && mkdir -p "${ANDROID_HOME}/cmdline-tools" \
    && mv /tmp/cmdline-tools/cmdline-tools "${ANDROID_HOME}/cmdline-tools/latest" \
    && rm -rf /tmp/cmdline-tools /tmp/cmdline-tools.zip \
    && yes | sdkmanager --licenses >/dev/null \
    && sdkmanager --install platform-tools "platforms;${ANDROID_PLATFORM}" "build-tools;${ANDROID_BUILD_TOOLS}"

WORKDIR /workspace
