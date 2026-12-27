ARG BASE_IMAGE=ghcr.io/bootcrew/arch-bootc:latest
FROM ${BASE_IMAGE}

# Core server + dev packages
RUN --mount=type=tmpfs,dst=/tmp --mount=type=cache,dst=/usr/lib/sysimage/cache/pacman \
    pacman -Syu --noconfirm \
    base-devel \
    bat \
    bind \
    bind-tools \
    buildah \
    btop \
    chromium \
    crane \
    curl \
    fastfetch \
    fd \
    fzf \
    gcc \
    git \
    github-cli \
    go \
    gnupg \
    gopls \
    grub \
    helm \
    htop \
    iproute2 \
    jq \
    k9s \
    kubectl \
    lazygit \
    less \
    lsof \
    lua \
    luarocks \
    make \
    man-db \
    mosh \
    neovim \
    net-tools \
    nodejs \
    npm \
    openssh \
    podman-compose \
    podman-docker \
    python \
    qemu-full \
    qemu-guest-agent \
    ripgrep \
    rsync \
    skopeo \
    stow \
    sudo \
    tailscale \
    tmux \
    traceroute \
    tree \
    ufw \
    unzip \
    vim \
    wget \
    yq \
    zsh \
    && pacman -S --clean --noconfirm

# Rebuild initramfs if pacman -Syu updated the kernel
RUN KDIR=$(find /usr/lib/modules -maxdepth 1 -type d -name '[0-9]*' | sort -V | tail -1) && \
    if [ ! -f "$KDIR/initramfs.img" ]; then \
        dracut --force "$KDIR/initramfs.img"; \
    fi

# One failed download would stop the whole build. Used as $CURL_RETRY below, not kept in the image.
ARG CURL_RETRY="--retry 5 --retry-all-errors --retry-delay 5"

# k3s binary (downloaded during build)
RUN K3S_VERSION=$(curl $CURL_RETRY -sSfL https://update.k3s.io/v1-release/channels | jq -r '.data[] | select(.id=="stable") | .latest') && \
    curl $CURL_RETRY -sSfL -o /usr/bin/k3s "https://github.com/k3s-io/k3s/releases/download/$(echo "$K3S_VERSION" | sed 's/+/%2B/g')/k3s" && \
    chmod +x /usr/bin/k3s && \
    ln -sf /usr/bin/k3s /usr/bin/crictl && \
    ln -sf /usr/bin/k3s /usr/bin/ctr

# k3s systemd service
COPY files/k3s.service /usr/lib/systemd/system/k3s.service
COPY files/20-ethernet.network /usr/lib/systemd/network/20-ethernet.network
COPY files/90-k3s-network.conf /usr/lib/sysctl.d/90-k3s-network.conf
COPY files/10-unqualified-search.conf /etc/containers/registries.conf.d/10-unqualified-search.conf
RUN mkdir -p /etc/containers && touch /etc/containers/nodocker

# ufw firewall - lockdown for public cloud
# Configure rules at build time; ufw enable requires iptables/kernel so
# we set ENABLED=yes and let systemd start it at boot
RUN ufw default deny incoming && \
    ufw default allow outgoing && \
    ufw allow ssh && \
    ufw allow 60000:61000/udp && \
    ufw allow in on tailscale0 && \
    ufw allow from 10.42.0.0/16 && \
    ufw allow from 10.43.0.0/16 && \
    ufw route allow from 10.42.0.0/16 && \
    ufw route allow to 10.42.0.0/16 && \
    ufw allow 41641/udp && \
    sed -i 's/^ENABLED=no/ENABLED=yes/' /etc/ufw/ufw.conf

# ESP sync scripts
# Installed to /usr/bin/ so they survive bootc upgrades (not /usr/local/ which maps to /var/)
COPY files/bootc-sync-esp.sh /usr/bin/bootc-sync-esp
RUN chmod +x /usr/bin/bootc-sync-esp

# Systemd services
COPY files/bootc-sync-esp.service /usr/lib/systemd/system/bootc-sync-esp.service
COPY files/bootc-sync-esp-finalize.service /usr/lib/systemd/system/bootc-sync-esp-finalize.service
COPY files/ensure-mosh-firewall.sh /usr/bin/ensure-mosh-firewall
COPY files/ensure-mosh-firewall.service /usr/lib/systemd/system/ensure-mosh-firewall.service
COPY files/tmux-main.service /usr/lib/systemd/system/tmux-main.service
COPY files/ensure-homebrew.sh /usr/bin/ensure-homebrew
COPY files/ensure-homebrew.service /usr/lib/systemd/system/ensure-homebrew.service
COPY files/homebrew.sh /etc/profile.d/homebrew.sh
COPY files/homebrew.Brewfile /usr/share/arch-bootc-hetzner/homebrew/Brewfile
RUN chmod +x /usr/bin/ensure-mosh-firewall
RUN chmod +x /usr/bin/ensure-homebrew

# Enable services
RUN systemctl enable sshd systemd-networkd systemd-resolved systemd-timesyncd tailscaled qemu-guest-agent serial-getty@ttyS0 bootc-sync-esp bootc-sync-esp-finalize ensure-mosh-firewall ensure-homebrew tmux-main ufw k3s

# Without /etc/vconsole.conf the first boot stops at a keymap prompt on the console,
# before sshd starts
RUN systemctl mask systemd-firstboot.service

# Timezone and locale
RUN ln -sf /usr/share/zoneinfo/UTC /etc/localtime && \
    echo "en_US.UTF-8 UTF-8" > /etc/locale.gen && \
    locale-gen && \
    echo "LANG=en_US.UTF-8" > /etc/locale.conf

# No root password. Recovery goes through the Hetzner rescue system.
RUN passwd -l root

# Create user bupd with zsh
RUN useradd -m -G wheel -s /bin/zsh bupd && \
    echo "%wheel ALL=(ALL:ALL) NOPASSWD: ALL" > /etc/sudoers.d/wheel

# yay (AUR helper)
RUN --mount=type=tmpfs,dst=/tmp \
    git clone https://aur.archlinux.org/yay-bin.git /tmp/yay-bin && \
    chown -R bupd:bupd /tmp/yay-bin && \
    runuser -u bupd -- bash -c "cd /tmp/yay-bin && makepkg --noconfirm" && \
    pacman -U --noconfirm /tmp/yay-bin/*.pkg.tar.zst && \
    runuser -u bupd -- yay -S --noconfirm oras

# SSH config - key-based auth only
RUN mkdir -p /etc/ssh/sshd_config.d && \
    printf 'PermitRootLogin no\nPasswordAuthentication no\nPubkeyAuthentication yes\nAllowUsers bupd\n' \
    > /etc/ssh/sshd_config.d/10-hetzner.conf

# SSH authorized key for bupd
RUN mkdir -p /var/home/bupd/.ssh && chmod 700 /var/home/bupd/.ssh && \
    echo "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDgOxVumFr4SNyhIXl5dfCYlZBON3EApcxrcBq3wvR/3BuY1jqJtmlppNffht6qmbAVOnJvJCxfQuWc5ju8O9/GSorVq+1qFmiIjIJv8hnqxed2BbHqko7jB1fgG3aDFUN6UhySYF2fBEcKWbAZEntOEuWo/ZrJyM2a/ktVd6aZrKghZ8HpN+PnX73ubYSTCrNUiAnDOssFJs6hpuPbAGUcTmG9E48kGKmbzBCRnxDbWotafwLj9PmTRT3e1TABRljd+UYnVkAmqXWFqEV12rMOZgPz/Lw6oKzrHdCUs1a325zpaek8Ffe3pzZtHIYERrft4pdTtnnaZQwoSxVkWaLvnBeuB1xqmDsGlF1xWNmMBbOanWZcwLIWkaVUaS/dvOju9xWGmOhhMjeUoMQodlPF+epwS5Iop2atm/uWzsGJBeZCGC/Yvcm8qgXo8EOWhHWjqopzVVr892QXrtwvOf6O+/7iVgYTtvoeNh9dAbiYbqFaJvLjIMOQ7UfzHtaO9Gc=" \
    > /var/home/bupd/.ssh/authorized_keys && \
    chmod 600 /var/home/bupd/.ssh/authorized_keys && \
    chown -R bupd:bupd /var/home/bupd/.ssh && \
    mkdir -p /var/home/bupd/code/OSS && chown -R bupd:bupd /var/home/bupd/code

# Repo setup script (bare worktrees for Harbor, Harbor CLI, and Harbor Satellite)
COPY files/setup-repos.sh /usr/bin/setup-repos
RUN chmod +x /usr/bin/setup-repos

# Bun (install to /usr/ so it survives bootc upgrades)
RUN curl -fsSL https://bun.sh/install | BUN_INSTALL=/usr bash && \
    runuser -u bupd -- bun --version && \
    runuser -u bupd -- bunx --version

# Claude Code (native binary)
RUN --mount=type=tmpfs,dst=/tmp \
    curl $CURL_RETRY -fsSL -o /tmp/install.sh https://claude.ai/install.sh && \
    bash /tmp/install.sh && \
    cp ~/.local/bin/claude /usr/bin/claude

# OpenAI Codex CLI
RUN npm install -g --prefix /usr @openai/codex

# Lima (direct download, no homebrew needed)
# The version comes from the redirect of the release page: the GitHub API has a low limit without a token
RUN --mount=type=tmpfs,dst=/tmp \
    LIMA_URL=$(curl $CURL_RETRY -sSfLI -o /dev/null -w '%{url_effective}' https://github.com/lima-vm/lima/releases/latest) && \
    LIMA_VERSION=${LIMA_URL##*/} && \
    curl $CURL_RETRY -sSfL -o /tmp/lima.tar.gz "https://github.com/lima-vm/lima/releases/download/${LIMA_VERSION}/lima-${LIMA_VERSION#v}-Linux-x86_64.tar.gz" && \
    tar -xzf /tmp/lima.tar.gz --no-same-owner --no-overwrite-dir -C /usr/ && \
    [ "$(stat -c %u:%g /usr /usr/bin | sort -u)" = 0:0 ]

# Clone and stow dotfiles (they carry .gitconfig; do not create one here, stow aborts on it)
# Pre-create agent config dirs as real dirs so stow merges into them (not dir-level symlinks)
RUN mkdir -p /var/home/bupd/.claude/skills /var/home/bupd/.codex/skills && \
    git clone https://github.com/bupd/dotfiles.git /var/home/bupd/dotfiles && \
    stow -d /var/home/bupd/dotfiles -t /var/home/bupd . && \
    chown -R bupd:bupd /var/home/bupd

# Claude Code + Codex + OpenCode: settings, agents, skills (self-contained in bootc repo)
COPY files/claude-settings.json /var/home/bupd/.claude/settings.json
COPY files/dot-claude/agents/ /var/home/bupd/.claude/agents/
COPY files/dot-claude/skills/ /var/home/bupd/.claude/skills/
COPY files/dot-agents/ /var/home/bupd/.agents/
COPY files/dot-codex/ /var/home/bupd/.codex/
COPY files/dot-opencode/ /var/home/bupd/.opencode/
RUN for skill in /var/home/bupd/.agents/skills/*/SKILL.md; do \
        name="$(basename "$(dirname "$skill")")"; \
        ln -sf "../../.agents/skills/$name" "/var/home/bupd/.claude/skills/$name"; \
    done && \
    npm ci --prefix /var/home/bupd/.opencode --omit=dev && \
    chown -R bupd:bupd /var/home/bupd/.claude /var/home/bupd/.codex /var/home/bupd/.agents /var/home/bupd/.opencode

# Server-specific sessionizer (overrides dotfiles version with correct paths)
COPY files/sessionizer /var/home/bupd/sessionizer
COPY files/tmux-osc52-copy /var/home/bupd/.local/bin/tmux-osc52-copy
RUN chmod +x /var/home/bupd/sessionizer && \
    mkdir -p /var/home/bupd/.local/bin && \
    ln -sf /var/home/bupd/sessionizer /var/home/bupd/.local/bin/sessionizer && \
    chmod +x /var/home/bupd/.local/bin/tmux-osc52-copy && \
    chown -R bupd:bupd /var/home/bupd/.local

# Zshrc (not managed by stow per .stow-local-ignore)
COPY files/zshrc /var/home/bupd/.zshrc
COPY files/tmux-bootc.conf /var/home/bupd/.config/tmux/bootc.conf
RUN chown bupd:bupd /var/home/bupd/.zshrc /var/home/bupd/sessionizer /var/home/bupd/.config/tmux/bootc.conf /var/home/bupd/.local/bin/tmux-osc52-copy

# Build leftovers that do not belong in a published image: root's tool state and caches,
# the Go module cache, and the dotfiles' git-crypt key and git objects
RUN rm -rf /var/roothome/.claude* /var/roothome/.npm /var/roothome/.cache /var/roothome/.local \
        /var/home/bupd/go /var/home/bupd/.cache /var/home/bupd/.git-crypt \
        /var/home/bupd/dotfiles/.git /var/home/bupd/dotfiles/.git-crypt

LABEL containers.bootc 1
RUN bootc container lint
