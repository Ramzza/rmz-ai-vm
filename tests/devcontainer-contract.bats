#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
  DEVCONTAINER_DIRECTORY="${REPO_ROOT}/.devcontainer"
  TEST_TMP_DIR="$(mktemp -d)"
  COMPOSE_PROJECT_STARTED=0
  COMPOSE_PROJECT_NAME=""
}

teardown() {
  if [[ "${COMPOSE_PROJECT_STARTED:-0}" == "1" ]]; then
    docker compose \
      --project-name "${COMPOSE_PROJECT_NAME}" \
      --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
      down --volumes --remove-orphans
  fi
  rm -rf -- "${TEST_TMP_DIR}"
}

@test "PRD-011: devcontainer mounts the parent and installs required runtimes and CLIs" {
  run ruby -rjson -ryaml -e '
    config_path, compose_path, dockerfile_path = ARGV
    keyring_entrypoint_path = File.join(File.dirname(dockerfile_path), "keyring-entrypoint.sh")
    raise "Missing devcontainer configuration" unless File.file?(config_path)
    raise "Missing Compose configuration" unless File.file?(compose_path)
    raise "Missing devcontainer Dockerfile" unless File.file?(dockerfile_path)
    raise "Missing keyring entrypoint" unless File.executable?(keyring_entrypoint_path)

    config = JSON.parse(File.read(config_path))
    compose = YAML.safe_load(File.read(compose_path))
    dockerfile = File.read(dockerfile_path)
    service = compose.fetch("services").fetch("workspace")
    workspace_mount = service.fetch("volumes").find { |volume| volume["target"] == "/workspace" }
    keyring_mount = service.fetch("volumes").find { |volume| volume["target"] == "/home/vscode/.local/share/keyrings" }
    keyring_packages = %w[dbus gnome-keyring libsecret-1-0 libsecret-tools]

    raise "Devcontainer must use the Compose configuration" unless config["dockerComposeFile"] == "compose.yaml"
    raise "Devcontainer must use the workspace service" unless config["service"] == "workspace"
    raise "Workspace must resolve to the mounted repository" unless config["workspaceFolder"] == "/workspace/${localWorkspaceFolderBasename}"
    raise "Devcontainer must use the vscode user" unless config["remoteUser"] == "vscode"
    raise "Compose must mount the repository parent at /workspace" unless workspace_mount && workspace_mount["source"] == "../.."
    raise "Compose must build the devcontainer Dockerfile" unless service.fetch("build").fetch("dockerfile") == ".devcontainer/Dockerfile"
    raise "Container must use Python 3.15" unless dockerfile.match?(/^FROM python:3\.15-slim\b/)
    raise "Container must install Node.js 22" unless dockerfile.include?("https://deb.nodesource.com/setup_22.x")
    raise "Container must install the nodejs package" unless dockerfile.include?("apt-get install --yes --no-install-recommends nodejs")
    raise "Container must install Copilot CLI with the official installer" unless dockerfile.include?("https://gh.io/copilot-install")
    claude_mount = service.fetch("volumes").find { |volume| volume["target"] == "/home/vscode/.claude" }
    claude_install = dockerfile.index("https://claude.ai/install.sh")
    raise "Container must install Claude Code with the official installer" unless claude_install
    raise "Claude Code must be installed for the vscode user" unless dockerfile.index(/^USER vscode$/) < claude_install
    raise "User-local directories must be writable by vscode" unless dockerfile.include?("install -d -o vscode -g vscode -m 0755 /home/vscode/.local /home/vscode/.local/bin /home/vscode/.local/share")
    raise "Claude Code must be on PATH" unless dockerfile.match?(%r{^ENV PATH="/home/vscode/\.local/bin:\$\{PATH\}"$})
    raise "Claude config directory must be writable only by vscode" unless dockerfile.include?("install -d -o vscode -g vscode -m 0700 /home/vscode/.claude")
    raise "Compose must set the Claude config directory" unless service.fetch("environment").fetch("CLAUDE_CONFIG_DIR") == "/home/vscode/.claude"
    raise "Compose must persist Claude Code state in a named volume" unless claude_mount && claude_mount["type"] == "volume" && claude_mount["source"] == "claude-config" && compose.fetch("volumes").key?("claude-config")
    raise "Container must run as vscode" unless dockerfile.match?(/^USER vscode$/)
    raise "Container must install D-Bus, GNOME Keyring, and libsecret tools" unless keyring_packages.all? { |package| dockerfile.include?(package) }
    raise "Container must copy the keyring entrypoint" unless dockerfile.include?("COPY .devcontainer/keyring-entrypoint.sh /usr/local/bin/keyring-entrypoint")
    raise "Container must start the keyring entrypoint" unless dockerfile.include?("ENTRYPOINT [\"/usr/local/bin/keyring-entrypoint\"]")
    raise "Keyring directory must be writable only by vscode" unless dockerfile.include?("install -d -o vscode -g vscode -m 0700 /home/vscode/.local/share/keyrings")
    raise "Compose must set the D-Bus session address" unless service.fetch("environment").fetch("DBUS_SESSION_BUS_ADDRESS") == "unix:path=/tmp/copilot-keyring-bus"
    raise "Compose must set the D-Bus runtime directory" unless service.fetch("environment").fetch("XDG_RUNTIME_DIR") == "/tmp/copilot-keyring-runtime"
    raise "Compose must persist the keyring data in a named volume" unless keyring_mount && keyring_mount["type"] == "volume" && keyring_mount["source"] == "copilot-keyring" && compose.fetch("volumes").key?("copilot-keyring")
    gh_config_mount = service.fetch("volumes").find { |volume| volume["target"] == "/home/vscode/.config/gh" }
    raise "User config directory must be owned by vscode" unless dockerfile.include?("install -d -o vscode -g vscode -m 0755 /home/vscode/.config")
    raise "GitHub CLI config directory must be writable only by vscode" unless dockerfile.include?("install -d -o vscode -g vscode -m 0700 /home/vscode/.config/gh")
    raise "Compose must persist GitHub CLI login state in a named volume" unless gh_config_mount && gh_config_mount["type"] == "volume" && gh_config_mount["source"] == "gh-config" && compose.fetch("volumes").key?("gh-config")
  ' \
    "${DEVCONTAINER_DIRECTORY}/devcontainer.json" \
    "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    "${DEVCONTAINER_DIRECTORY}/Dockerfile"

  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}

@test "PRD-011: initializes Copilot after devcontainer creation" {
  grep -F -q \
    '"postCreateCommand": "bash provision/copilot-init.sh"' \
    "${DEVCONTAINER_DIRECTORY}/devcontainer.json"
  grep -E -q '^[[:space:]]+jq([[:space:]]|$)' \
    "${DEVCONTAINER_DIRECTORY}/Dockerfile"
}

@test "PRD-011: keyring entrypoint initializes the empty login keyring" {
  local stub_directory="${TEST_TMP_DIR}/bin"
  local call_log="${TEST_TMP_DIR}/calls"
  local bus_socket="${TEST_TMP_DIR}/dbus"
  local runtime_directory="${TEST_TMP_DIR}/runtime"
  mkdir -p "${stub_directory}"
  mkdir -p "${runtime_directory}/keyring"
  touch "${runtime_directory}/keyring/control" "${bus_socket}"

  cat >"${stub_directory}/dbus-daemon" <<'SH'
#!/usr/bin/env bash
printf 'dbus-daemon %s\n' "$*" >>"${KEYRING_CALL_LOG}"
SH
  cat >"${stub_directory}/gnome-keyring-daemon" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$*" == "--start --components=secrets" ]]; then
  printf 'GNOME_KEYRING_CONTROL=%q; export GNOME_KEYRING_CONTROL\n' "${KEYRING_CONTROL}"
fi
if [[ "$*" == "--login" ]]; then
  keyring_input="$(cat)"
  [[ -z "${keyring_input}" ]]
fi
printf 'gnome-keyring-daemon %s\n' "$*" >>"${KEYRING_CALL_LOG}"
SH
  chmod +x "${stub_directory}/dbus-daemon" "${stub_directory}/gnome-keyring-daemon"

  run env \
    "PATH=${stub_directory}:${PATH}" \
    "KEYRING_CALL_LOG=${call_log}" \
    "KEYRING_CONTROL=${TEST_TMP_DIR}/keyring-control" \
    "DBUS_SESSION_BUS_ADDRESS=unix:path=${bus_socket}" \
    "XDG_RUNTIME_DIR=${runtime_directory}" \
    "${DEVCONTAINER_DIRECTORY}/keyring-entrypoint.sh" \
    bash -c 'printf "%s|%s|%s|%s\n" "$DBUS_SESSION_BUS_ADDRESS" "$XDG_RUNTIME_DIR" "$GNOME_KEYRING_CONTROL" "$1"' _ "keyring ready"

  [ "$status" -eq 0 ]
  [ "$output" = "unix:path=${bus_socket}|${runtime_directory}|${TEST_TMP_DIR}/keyring-control|keyring ready" ]
  [ ! -e "${runtime_directory}/keyring" ]
  [ ! -e "${bus_socket}" ]
  [ "$(sed -n '1p' "${call_log}")" = "dbus-daemon --session --address=unix:path=${bus_socket} --fork --nopidfile" ]
  [ "$(sed -n '2p' "${call_log}")" = "gnome-keyring-daemon --login" ]
  [ "$(sed -n '3p' "${call_log}")" = "gnome-keyring-daemon --start --components=secrets" ]
  [ "$(wc -l <"${call_log}")" -eq 3 ]
}

@test "PRD-011: Secret Service stores and retrieves a keyring secret" {
  if [[ "${RUN_DEVCONTAINER_SMOKE:-0}" != "1" ]]; then
    skip "set RUN_DEVCONTAINER_SMOKE=1 to run the Docker integration test"
  fi

  COMPOSE_PROJECT_NAME="rmz-keyring-smoke-$$"
  COMPOSE_PROJECT_STARTED=1
  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    up --build --detach workspace
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }

  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    exec -T workspace bash -lc '
      set -euo pipefail
      command -v secret-tool >/dev/null
      gh --version >/dev/null
      trap "secret-tool clear service copilot-cli smoke test >/dev/null 2>&1 || true" EXIT
      printf "%s" "synthetic-keyring-test" |
        secret-tool store --label="rmz-keyring-smoke" service copilot-cli smoke test
      secret_value="$(secret-tool lookup service copilot-cli smoke test)"
      test "${secret_value}" = "synthetic-keyring-test"
    '
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}

@test "PRD-011: devcontainer installs latest gh from GitHub's official stable repository" {
  local dockerfile="${DEVCONTAINER_DIRECTORY}/Dockerfile"
  grep -F -q 'install -d -m 0755 /etc/apt/keyrings' "${dockerfile}"
  grep -F -q 'curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg' "${dockerfile}"
  grep -F -q 'chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg' "${dockerfile}"
  grep -F -q '"deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list' "${dockerfile}"
  grep -F -q 'apt-get install --yes --no-install-recommends nodejs gh' "${dockerfile}"
  ! grep -E -q '(^|[[:space:]])gh=[^[:space:]]' "${dockerfile}"

  # The repository must be configured before the apt-get update that precedes the gh install.
  local source_line install_line
  source_line="$(grep -n -F '/etc/apt/sources.list.d/github-cli.list' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  install_line="$(grep -n -F 'no-install-recommends nodejs gh' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  [ -n "${source_line}" ] && [ -n "${install_line}" ] && [ "${source_line}" -lt "${install_line}" ]
}

@test "PRD-012: devcontainer installs the Android build toolchain" {
  local dockerfile="${DEVCONTAINER_DIRECTORY}/Dockerfile"
  local package
  for package in openjdk-25-jdk-headless unzip wget git curl; do
    grep -E -q "^[[:space:]]+${package}([[:space:]]|$)" "${dockerfile}" ||
      { printf 'Missing APT package %s\n' "${package}" >&2; false; }
  done

  grep -F -q 'ln -s "/usr/lib/jvm/java-25-openjdk-$(dpkg --print-architecture)" /usr/lib/jvm/java-25-openjdk' "${dockerfile}"
  grep -F -x -q 'ENV JAVA_HOME=/usr/lib/jvm/java-25-openjdk' "${dockerfile}"
  grep -F -x -q 'ENV ANDROID_HOME=/opt/android-sdk' "${dockerfile}"
  grep -F -x -q 'ENV ANDROID_SDK_ROOT=/opt/android-sdk' "${dockerfile}"
  grep -F -x -q 'ENV PATH="${JAVA_HOME}/bin:${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}"' "${dockerfile}"
  grep -F -q 'install -d -o vscode -g vscode -m 0755 /opt/android-sdk' "${dockerfile}"

  grep -E -q '^ARG ANDROID_CMDLINE_TOOLS_BUILD=[0-9]+$' "${dockerfile}"
  grep -E -q '^ARG ANDROID_CMDLINE_TOOLS_SHA1=[0-9a-f]{40}$' "${dockerfile}"
  grep -E -q '^ARG ANDROID_PLATFORM=android-[0-9.]+$' "${dockerfile}"
  grep -E -q '^ARG ANDROID_BUILD_TOOLS=[0-9]+\.[0-9]+\.[0-9]+$' "${dockerfile}"
  grep -F -q 'https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_BUILD}_latest.zip' "${dockerfile}"
  grep -F -q 'sha1sum --check --strict' "${dockerfile}"
  grep -F -q '"${ANDROID_HOME}/cmdline-tools/latest"' "${dockerfile}"
  grep -F -q 'yes | sdkmanager --licenses' "${dockerfile}"
  grep -F -q 'sdkmanager --install platform-tools "platforms;${ANDROID_PLATFORM}" "build-tools;${ANDROID_BUILD_TOOLS}"' "${dockerfile}"

  # The SDK is populated by vscode so Gradle can add components the project needs.
  local user_line sdk_line
  user_line="$(grep -n -x 'USER vscode' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  sdk_line="$(grep -n -F 'sdkmanager --install' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  [ -n "${user_line}" ] && [ -n "${sdk_line}" ] && [ "${user_line}" -lt "${sdk_line}" ]
}

@test "PRD-012: Android toolchain runs in the container" {
  if [[ "${RUN_DEVCONTAINER_SMOKE:-0}" != "1" ]]; then
    skip "set RUN_DEVCONTAINER_SMOKE=1 to run the Docker integration test"
  fi

  COMPOSE_PROJECT_NAME="rmz-android-smoke-$$"
  COMPOSE_PROJECT_STARTED=1
  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    up --build --detach workspace
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }

  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    exec -T workspace bash -c '
      set -euxo pipefail
      test "${ANDROID_HOME}" = /opt/android-sdk
      test "${ANDROID_SDK_ROOT}" = /opt/android-sdk
      test "${JAVA_HOME}" = /usr/lib/jvm/java-25-openjdk
      test "$(command -v java)" = "${JAVA_HOME}/bin/java"
      java -version 2>&1 | grep -E -q "version \"25[.\"]"
      test "$(command -v sdkmanager)" = "${ANDROID_HOME}/cmdline-tools/latest/bin/sdkmanager"
      test "$(command -v adb)" = "${ANDROID_HOME}/platform-tools/adb"
      adb version >/dev/null
      installed="$(sdkmanager --list_installed 2>/dev/null)"
      grep -E -q "^[[:space:]]*platform-tools[[:space:]]" <<<"${installed}"
      grep -E -q "^[[:space:]]*platforms[;/]android-" <<<"${installed}"
      grep -E -q "^[[:space:]]*build-tools[;/]" <<<"${installed}"
      test -w "${ANDROID_HOME}"
      command -v git unzip curl wget >/dev/null
    '
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}

@test "PRD-014: devcontainer installs Playwright with Chromium for web app testing" {
  local dockerfile="${DEVCONTAINER_DIRECTORY}/Dockerfile"

  grep -F -x -q 'ENV PLAYWRIGHT_BROWSERS_PATH=/ms-playwright' "${dockerfile}"
  grep -F -x -q 'ENV NODE_PATH=/usr/lib/node_modules' "${dockerfile}"
  grep -F -q 'install -d -o vscode -g vscode -m 0755 /ms-playwright' "${dockerfile}"

  # The library and CLI are unpinned so each image build gets the latest release.
  grep -E -q 'npm install --global playwright([[:space:]]|$)' "${dockerfile}"
  ! grep -E -q 'npm install --global playwright@' "${dockerfile}"

  # System libraries need root; the browser is downloaded by vscode so projects can add browser revisions.
  local user_line deps_line browser_line
  user_line="$(grep -n -x 'USER vscode' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  deps_line="$(grep -n -F 'playwright install-deps chromium' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  browser_line="$(grep -n -x 'RUN playwright install chromium' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  [ -n "${user_line}" ] && [ -n "${deps_line}" ] && [ -n "${browser_line}" ]
  [ "${deps_line}" -lt "${user_line}" ] && [ "${user_line}" -lt "${browser_line}" ]

  grep -F -q 'Playwright' "${REPO_ROOT}/README.md"
  grep -F -q 'PLAYWRIGHT_BROWSERS_PATH' "${REPO_ROOT}/README.md"
}

@test "PRD-014: Playwright drives headless Chromium in the container" {
  if [[ "${RUN_DEVCONTAINER_SMOKE:-0}" != "1" ]]; then
    skip "set RUN_DEVCONTAINER_SMOKE=1 to run the Docker integration test"
  fi

  COMPOSE_PROJECT_NAME="rmz-playwright-smoke-$$"
  COMPOSE_PROJECT_STARTED=1
  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    up --build --detach workspace
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }

  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    exec -T workspace bash -c '
      set -euxo pipefail
      test "$(id -un)" = vscode
      test "${PLAYWRIGHT_BROWSERS_PATH}" = /ms-playwright
      test -w "${PLAYWRIGHT_BROWSERS_PATH}"
      playwright --version | grep -E -q "^Version [0-9]+\."
      site="$(mktemp -d)"
      printf "<title>rmz-playwright-smoke</title><h1 id=greeting>ready</h1>" >"${site}/index.html"
      python3 -m http.server 8765 --bind 127.0.0.1 --directory "${site}" >/dev/null 2>&1 &
      server_pid=$!
      cd /tmp
      node -e "
        const { chromium } = require(\"playwright\");
        (async () => {
          const browser = await chromium.launch();
          const page = await browser.newPage();
          for (let attempt = 0; attempt < 50; attempt += 1) {
            try { await page.goto(\"http://127.0.0.1:8765/\"); break; }
            catch (error) { if (attempt === 49) throw error; await page.waitForTimeout(100); }
          }
          const title = await page.title();
          const greeting = await page.textContent(\"#greeting\");
          await browser.close();
          if (title !== \"rmz-playwright-smoke\" || greeting !== \"ready\") {
            throw new Error(\"Unexpected page: \" + title + \" / \" + greeting);
          }
        })().catch((error) => { console.error(error); process.exit(1); });
      "
      kill "${server_pid}"
    '
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}

@test "PRD-015: android wrapper forwards arguments with --no-metrics" {
  local wrapper="${DEVCONTAINER_DIRECTORY}/android-no-metrics.sh"
  local sdk="${TEST_TMP_DIR}/sdk"
  [ -x "${wrapper}" ]

  mkdir -p "${sdk}/cmdline-tools/latest/bin"
  cat >"${sdk}/cmdline-tools/latest/bin/android" <<'STUB'
#!/usr/bin/env bash
printf '<%s>' "$@"
exit 7
STUB
  chmod +x "${sdk}/cmdline-tools/latest/bin/android"

  run env ANDROID_HOME="${sdk}" "${wrapper}" run --apks 'a b.apk' ''
  [ "$status" -eq 7 ]
  [ "$output" = '<--no-metrics><run><--apks><a b.apk><>' ]
}

@test "PRD-015: devcontainer puts the android wrapper ahead of the SDK on PATH" {
  local dockerfile="${DEVCONTAINER_DIRECTORY}/Dockerfile"
  grep -F -x -q 'COPY --chmod=0755 .devcontainer/android-no-metrics.sh /usr/local/lib/android-no-metrics/android' "${dockerfile}"

  # Later ENV PATH lines prepend, so the wrapper directory must be added after the SDK directories.
  local sdk_path_line wrapper_path_line
  sdk_path_line="$(grep -n -F 'ENV PATH="${JAVA_HOME}/bin:${ANDROID_HOME}/cmdline-tools/latest/bin:' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  wrapper_path_line="$(grep -n -x -F 'ENV PATH="/usr/local/lib/android-no-metrics:${PATH}"' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  [ -n "${sdk_path_line}" ] && [ -n "${wrapper_path_line}" ] && [ "${sdk_path_line}" -lt "${wrapper_path_line}" ]

  # sdkmanager calls its sibling android launcher directly unless ANDROID_CLI_BIN names another one;
  # both must be in place before the image build first runs sdkmanager.
  local cli_bin_line copy_line sdkmanager_line
  cli_bin_line="$(grep -n -x -F 'ENV ANDROID_CLI_BIN=/usr/local/lib/android-no-metrics/android' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  copy_line="$(grep -n -F '.devcontainer/android-no-metrics.sh' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  sdkmanager_line="$(grep -n -F 'sdkmanager --licenses' "${dockerfile}" | head -n 1 | cut -d: -f1)"
  [ -n "${cli_bin_line}" ] && [ -n "${copy_line}" ] && [ -n "${sdkmanager_line}" ]
  [ "${cli_bin_line}" -lt "${sdkmanager_line}" ] && [ "${copy_line}" -lt "${sdkmanager_line}" ]

  grep -F -q -- '--no-metrics' "${REPO_ROOT}/README.md"
  grep -F -q 'ANDROID_CLI_BIN' "${REPO_ROOT}/README.md"
}

@test "PRD-015: android runs without collecting metrics in the container" {
  if [[ "${RUN_DEVCONTAINER_SMOKE:-0}" != "1" ]]; then
    skip "set RUN_DEVCONTAINER_SMOKE=1 to run the Docker integration test"
  fi

  COMPOSE_PROJECT_NAME="rmz-android-cli-smoke-$$"
  COMPOSE_PROJECT_STARTED=1
  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    up --build --detach workspace
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }

  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    exec -T workspace bash -c '
      set -euxo pipefail
      test "$(command -v android)" = /usr/local/lib/android-no-metrics/android
      test "${ANDROID_CLI_BIN}" = /usr/local/lib/android-no-metrics/android
      android info >/dev/null
      sdkmanager --list_installed >/dev/null
      spool="${HOME}/.android/cli/analytics/metrics/spool"
      test ! -d "${spool}" || test -z "$(ls -A "${spool}")"
    '
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}

@test "PRD-011: README documents Docker installation on Windows and Ubuntu" {
  grep -F -q \
    'winget install --id Docker.DockerDesktop --exact --accept-source-agreements --accept-package-agreements' \
    "${REPO_ROOT}/README.md"
  grep -F -q \
    'sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin' \
    "${REPO_ROOT}/README.md"
  grep -F -q 'sudo usermod -aG docker "$USER"' "${REPO_ROOT}/README.md"
}

@test "PRD-016: devcontainer git config sets the commit identity and trusts mounted repositories" {
  local repository="${TEST_TMP_DIR}/repository"

  run env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL -u EMAIL \
    GIT_CONFIG_SYSTEM="${DEVCONTAINER_DIRECTORY}/gitconfig" \
    GIT_CONFIG_GLOBAL=/dev/null \
    bash -c '
      set -euo pipefail
      git init --quiet "$1"
      git -C "$1" commit --quiet --allow-empty --message "identity check"
      git -C "$1" log -1 --format="%an <%ae>|%cn <%ce>"
      git config --system --get-all safe.directory
    ' bash "${repository}"

  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
  [ "${lines[0]}" = "Ramzza <thezniqer@gmail.com>|Ramzza <thezniqer@gmail.com>" ]
  [ "${lines[1]}" = "/workspace/*" ]
  [ "${#lines[@]}" -eq 2 ]
}

@test "PRD-016: devcontainer installs the system git config" {
  grep -F -x -q \
    'COPY --chmod=0644 .devcontainer/gitconfig /etc/gitconfig' \
    "${DEVCONTAINER_DIRECTORY}/Dockerfile"
}

@test "PRD-016: container user commits in the mounted repository" {
  if [[ "${RUN_DEVCONTAINER_SMOKE:-0}" != "1" ]]; then
    skip "set RUN_DEVCONTAINER_SMOKE=1 to run the Docker integration test"
  fi

  COMPOSE_PROJECT_NAME="rmz-git-identity-smoke-$$"
  COMPOSE_PROJECT_STARTED=1
  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    up --build --detach workspace
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }

  run docker compose \
    --project-name "${COMPOSE_PROJECT_NAME}" \
    --file "${DEVCONTAINER_DIRECTORY}/compose.yaml" \
    exec -T workspace bash -c '
      set -euxo pipefail
      git -C "/workspace/$1" status --short >/dev/null
      repository="$(mktemp -d)"
      git -C "${repository}" init --quiet
      git -C "${repository}" commit --quiet --allow-empty --message "identity check"
      test "$(git -C "${repository}" log -1 --format="%an <%ae>")" = "Ramzza <thezniqer@gmail.com>"
    ' bash "$(basename "${REPO_ROOT}")"
  [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}
