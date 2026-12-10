# Copilot CLI Ubuntu VM

This repository provides a reproducible Ubuntu 22.04 development VM and an optional Docker devcontainer for GitHub Copilot CLI. Both mount the parent projects directory at `/workspace`.

Business requirements are defined in [`PRD.md`](PRD.md), with every requirement mapped to automated tests.

## Host prerequisites

- Vagrant
- VirtualBox
- Docker Desktop with Compose v2 (Windows 11) or Docker Engine with the Compose plugin (Ubuntu) for the devcontainer
- Hardware virtualization enabled in firmware
- At least 16 GB of host RAM is recommended, with 8 GB available for the VM

The VM defaults to 4 CPUs and 8 GB of memory. Its editable VirtualBox attributes are in the root-level `vm-config.json`.

### Windows installation

Install the prerequisites from an elevated PowerShell:

```powershell
winget install --id Oracle.VirtualBox --exact --accept-source-agreements --accept-package-agreements
winget install --id Hashicorp.Vagrant --exact --accept-source-agreements --accept-package-agreements
```

Close and reopen PowerShell after installation so the updated `PATH` is loaded.

### Ubuntu installation

Install the prerequisites with APT:

```bash
sudo apt update
sudo apt install -y virtualbox vagrant
```

If your Ubuntu release does not provide a suitable Vagrant package, use the official package from [Vagrant Downloads](https://developer.hashicorp.com/vagrant/install):

```bash
curl -fsSL https://releases.hashicorp.com/vagrant/latest/index.txt
```

Then download and install the current `vagrant_*.deb` for your architecture. Log out and back in if your user needs to be added to the `vboxusers` group:

```bash
sudo usermod -aG vboxusers "$USER"
```

### Docker installation for the devcontainer

On Windows 11, install Docker Desktop from an elevated PowerShell:

```powershell
winget install --id Docker.DockerDesktop --exact --accept-source-agreements --accept-package-agreements
```

Start Docker Desktop and use its WSL 2 Linux engine. Verify Docker Compose is available:

```powershell
docker compose version
```

On Ubuntu, install Docker Engine from Docker's official APT repository, including the Compose plugin:

```bash
sudo apt update
sudo apt install -y ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu \
  $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}") stable" |
  sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo usermod -aG docker "$USER"
```

Log out and back in for the Docker group change to take effect. Membership in the `docker` group grants root-equivalent privileges.

## Use the devcontainer

The `.devcontainer` directory configures a Linux container with Copilot CLI, Claude Code, GitHub CLI (`gh`), Node.js v22, Python 3.15, and an Android build toolchain (OpenJDK 25 and the Android SDK). It mounts the parent of this repository at `/workspace`, so this repository and sibling projects are available in the container.

Copilot CLI `/login` credentials use the container's GNOME Keyring and persist in a Docker volume across container stop, recreation, and removal. For headless startup, the keyring is automatically created and unlocked with an empty passphrase; the volume is not protected by a keyring password, and anyone with access to Docker can access its contents.

GitHub CLI is installed from GitHub's official stable APT repository; run `gh auth login` once. Its token is stored in the same persistent keyring, and its account configuration (`~/.config/gh`) persists in the `gh-config` Docker volume, so the login survives host restarts and container recreation.

Git commits in the container are authored as `Ramzza <thezniqer@gmail.com>`, set in the image's system Git config (`/etc/gitconfig`, from `.devcontainer/gitconfig`), which also marks repositories under `/workspace` as safe because the mounted host files are not owned by the container user. Settings in `~/.gitconfig` or a repository's own config take precedence. After changing `.devcontainer/gitconfig`, run `rmz-container --recreate`.

Claude Code is installed for the container user; run `claude` and log in once. Its configuration and credentials persist in the `claude-config` Docker volume across container recreation and removal.

For Android development, the image includes OpenJDK 25, the Android SDK command-line tools, `platform-tools` (`adb`), `platforms;android-37.0`, and `build-tools;37.0.0`, with all SDK licenses accepted. `JAVA_HOME`, `ANDROID_HOME`, and `ANDROID_SDK_ROOT` (`/opt/android-sdk`) are set, and `sdkmanager` and `adb` are on `PATH`. Build with the project's Gradle wrapper (`./gradlew`), which downloads Gradle on first use and needs network access. To match a project's `compileSdk` and build tools, change the `ANDROID_PLATFORM` and `ANDROID_BUILD_TOOLS` defaults in `.devcontainer/Dockerfile`; then run `rmz-container --recreate` to rebuild the image and recreate the container. The SDK is writable by the container user, so Gradle can also download missing components itself. The Android CLI (`android`) always runs with `--no-metrics` through a wrapper on `PATH`, and `sdkmanager`, which now delegates to the Android CLI, uses the same wrapper through `ANDROID_CLI_BIN`, so neither sends usage metrics or crash reports; the Android CLI's one-time terms notice still mentions the flag.

For web app testing, the image includes the latest Playwright library and CLI, installed globally, and headless Chromium with its system libraries, so Claude Code, Copilot CLI, or you can drive a browser without per-project setup. Run `playwright --version`, use `playwright screenshot <url> page.png`, or `require("playwright")` from a Node.js script anywhere, because `NODE_PATH` includes the global modules. Browsers are stored in `PLAYWRIGHT_BROWSERS_PATH` (`/ms-playwright`), which the container user owns, so a project that pins another Playwright version can run `npx playwright install chromium` to add its matching browser. Other browsers (`firefox`, `webkit`) need their system libraries, which require a root shell (`docker exec --user root`) to run `playwright install-deps`.

VS Code Dev Containers initializes Copilot after workspace creation using the same `provision/copilot-init.sh` script as the VM: it registers the RMZ marketplace, links repository instructions, and applies managed settings. The Windows `rmz-container` command runs this initialization before opening its shell whenever it creates or recreates the container. For Copilot CLI, the `rmz-ai-skills` plugin remains a separate install:

```bash
copilot plugin install rmz-ai-skills@rmz-ai-marketplace
```

When Claude Code is installed, as in the devcontainer, the same initialization registers the RMZ marketplace with Claude Code but does not install or enable its plugins for Claude Code. To load the RMZ skills in Claude Code, install the plugin yourself; it then uses the same skill tree as Copilot CLI and stays installed across later initializations:

```bash
claude plugin install rmz-ai-skills@rmz-ai-marketplace
```

The VM does not install Claude Code, so `copilot-init` skips this step there. If the Claude Code marketplace registration fails, for example without network access, initialization prints a warning and continues.

On Windows, run the setup script once from this repository to add `rmz-container` to your PowerShell profile:

```powershell
.\scripts\setup-rmz-container.ps1
```

Open a new PowerShell session, then run:

```powershell
rmz-container
```

The command can be run from any working directory and opens an interactive Bash shell in `/workspace`, the mounted projects directory. If the container already exists, it is started if needed and reused as is: the command does not rebuild, recreate, or reinitialize it, so you can run it again to open another shell while earlier sessions keep running. Otherwise it builds the image if needed (cached), creates the container, and initializes Copilot first. Devcontainer definition changes and tool updates are applied only on request:

- `--recreate` rebuilds the image from the Docker cache (so only steps affected by a definition change run again) and recreates the container.
- `--update` rebuilds the image without the cache, pulling the base image and downloading the latest tools (Copilot CLI, Claude Code, `gh`, Node.js, Playwright), and recreates the container.
- `--stop` stops the container; `--down` stops and removes it.

Recreating the container ends every shell and process running in it; the persistent volumes (keyring, Claude Code and `gh` configuration) are kept.

```powershell
rmz-container --recreate
rmz-container --update
rmz-container --stop
rmz-container --down
```

The same configuration can be opened with the VS Code Dev Containers extension.

## Create and use the VM

### Start with `rmz-copilot` from the host

Run the setup script once from this repository to add `rmz-copilot` to your current user's shell profile.

**Windows PowerShell:**

```powershell
.\scripts\setup-rmz-copilot.ps1
```

Open a new PowerShell session, then run:

```powershell
rmz-copilot
```

**Linux Bash or Zsh:**

```bash
bash scripts/setup-rmz-copilot.sh
```

Open a new terminal, then run:

```bash
rmz-copilot
```

The command runs on the host: it changes to this repository, runs `vagrant up`, and then runs `vagrant ssh` only if startup succeeds. The guest shell starts in `/workspace`, the mounted projects directory. Run `rmz-copilot --off` to suspend the VM from this repository without opening a guest shell.

After the first VM start, run `gh auth login` from the guest shell to authenticate the GitHub CLI:

```sh
gh auth login
```

### Manual startup

From this directory:

```sh
vagrant up
vagrant ssh
copilot-init # optional: register the plugin marketplace and import instructions/settings
copilot
rmz-autopilot # optional: start in Autopilot and YOLO modes with a 30 AI-credit session limit
```

`copilot-init` registers the RMZ plugin marketplace, links this repository's instructions, and applies its managed settings. To load the RMZ skills, install the plugin after initialization:

```sh
copilot plugin install rmz-ai-skills@rmz-ai-marketplace
```

On the first Copilot CLI launch, authenticate with `/login`, or provide `GH_TOKEN`/`GITHUB_TOKEN` when starting the VM. Run `rmz-autopilot` to start Copilot in Autopilot and YOLO modes with a 30 AI-credit limit for that session. You can also press `Shift+Tab` in Copilot CLI to change modes; Copilot persists the selected mode in its user configuration.

The host directory containing this repository's parent is available at `/workspace`; this repository is mounted under `/workspace/<repository-folder>`, and future projects can be created alongside it. Edits made there remain on the host and are available after recreating the VM.

## Recreate or tune the VM

Edit `vm-config.json` to set a fixed VirtualBox machine name, CPU count, or memory allocation (`memory_mb`, in MB). The default `"name": null` lets Vagrant generate a unique VM name instead of reusing a global `copilot-dev` directory. For a running VM, apply CPU or memory changes with `vagrant reload`.

```sh
vagrant destroy -f
vagrant up
```

The `VM_NAME`, `VM_CPUS`, and `VM_MEMORY_MB` environment variables override the corresponding config-file values for a Vagrant command. Use `VM_NAME` only when you need a fixed name that is not already used by another VM or leftover VM directory:

```sh
# PowerShell
$env:VM_CPUS = "6"
$env:VM_MEMORY_MB = "12288"
vagrant up
```

```sh
# Bash
VM_CPUS=6 VM_MEMORY_MB=12288 vagrant up
```

To rerun provisioning after changing `provision/bootstrap.sh` or to install new system dependencies in an existing VM:

```sh
vagrant provision
```

The first `vagrant provision` after this settings update installs `jq`, which `copilot-init` uses to merge managed settings. After that, VM repository instruction or settings changes only require rerunning `copilot-init`; marketplace plugin changes are managed with `copilot plugin update <plugin-name>`.

## Copilot CLI recovery

If Copilot exits unexpectedly and the terminal begins printing mouse-report sequences, run `reset` or open a new terminal. A `no platform package found` error indicates an incomplete Copilot CLI installation; reinstall the current upstream release with:

```sh
vagrant provision
```

If the process was terminated with `SIGKILL`, check for an out-of-memory kill from inside the VM:

```sh
journalctl -k --since "10 minutes ago" | grep -Ei 'oom|out of memory|killed process'
```

Increase `memory_mb` in `vm-config.json` (or override it with `VM_MEMORY_MB`) if the kernel log confirms memory pressure, then reload the VM.

## Run tests

The VM includes [Bats](https://bats-core.readthedocs.io/). Run the unit tests from the repository root:

```sh
bats tests
bash tests/shell-line-endings.sh
```

The default suite does not boot a VM. To run the separate end-to-end Vagrant smoke test, use a host with Vagrant, VirtualBox, hardware virtualization, and internet access:

```sh
RUN_VAGRANT_SMOKE=1 bats tests/vagrant-smoke.bats
```

The smoke test uses an isolated project copy, a unique VirtualBox name, and a temporary `VAGRANT_HOME`; it checks that Copilot opens in a pseudo-terminal before initialization, runs `copilot-init`, verifies the marketplace registration and imported instructions/settings, and destroys the test VM.

To verify the devcontainer's GNOME Keyring Secret Service with a real secret write/read, use a host with Docker Compose and internet access:

```sh
RUN_DEVCONTAINER_SMOKE=1 bats tests/devcontainer-contract.bats
```

This smoke test builds an isolated container and removes its temporary container and keyring volume afterward.

On Windows, run the PowerShell host-command tests with:

```powershell
.\tests\rmz-copilot-windows.ps1
.\tests\rmz-container-windows.ps1
```

## Copilot configuration

Provisioning installs the system-wide `copilot-init` command but leaves the VM user's `~/.copilot` profile untouched. Run `copilot-init` inside the VM to register `Ramzza/rmz-ai-marketplace`, link this repository's `.github/copilot-instructions.md`, and merge `provision/copilot-settings.json` into `~/.copilot/settings.json`. The managed settings select `gpt-6-luna` at `max` effort, hide the Gists tab, and enable every documented `footer.show*` status-line field (the CLI calls this display the footer). Each run reapplies those managed values, avoids duplicate marketplace registration, preserves unrelated preferences and conflicting user-owned instruction targets, and removes only stale skill symlinks from the VM repository's former `.github/skills/` directory. Marketplace plugins are not installed automatically for Copilot CLI; install the skill collection with `copilot plugin install rmz-ai-skills@rmz-ai-marketplace`. Where Claude Code is installed, `copilot-init` only registers the marketplace for Claude Code and leaves its plugins disabled.

The `rmz-ai-skills` plugin in the marketplace contains all former VM skills, including the document/PDFtk, `playwright-explore-website`, and RMZ workflow skills with their scripts, references, and test instructions. Third-party attribution is preserved in the plugin's `THIRD-PARTY-LICENSES.md`. The `pdftk-server` skill uses the `pdftk` package installed by provisioning.

## Installed tooling

The provisioner installs Git, Git LFS, GitHub CLI, GitHub Copilot CLI using the [official Linux install script](https://gh.io/copilot-install), Microsoft Visual Studio Code, Python 3 with virtual-environment support, Node.js v22 and npm, `pdftk`, jq, ripgrep, fd, direnv, tmux, zsh, build tools, ShellCheck, and Bats. The installer runs as root and places the CLI in `/usr/local/bin`, so `copilot` is available system-wide; `copilot-init` is registered there as a separate manual command. Node.js v22 and npm are installed from NodeSource's 22.x APT repository for development; Copilot itself is installed separately with GitHub's official installer.

During provisioning, `npm config set bin-links false --location=user` runs as the development user. This avoids npm's executable symlinks on the host-shared VirtualBox workspace; npm therefore does not create `node_modules/.bin` links there. Reprovision with `vagrant provision` to install the latest stable CLI release and apply provisioning changes.

Autopilot is selected inside the CLI with `Shift+Tab`. The `code` command is also available.

The default VM is headless (`vb.gui = false`), so the graphical VS Code application is installed but is not displayed inside the VM unless you add a graphical desktop and display support. For a typical workflow, use VS Code on the host with the `/workspace` folder, or connect using VS Code Remote - SSH.
