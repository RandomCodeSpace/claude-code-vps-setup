#!/bin/bash
# ============================================================
# Reset VPS Setup — Undo everything installed by secure-vps-setup.sh
# Run as root: sudo bash reset-vps-setup.sh
# ============================================================

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

print_status()  { echo -e "${GREEN}[✓]${NC} $1"; }
print_warning() { echo -e "${YELLOW}[!]${NC} $1"; }
print_error()   { echo -e "${RED}[✗]${NC} $1"; }

# --- Check root ---
if [ "$EUID" -ne 0 ]; then
    print_error "Please run as root: sudo bash reset-vps-setup.sh"
    exit 1
fi

PKG_MANAGER="apt"
if command -v dnf >/dev/null 2>&1; then
    PKG_MANAGER="dnf"
elif command -v yum >/dev/null 2>&1; then
    PKG_MANAGER="yum"
elif ! command -v apt-get >/dev/null 2>&1; then
    print_error "No supported package manager found (apt/dnf/yum)."
    exit 1
fi

export DEBIAN_FRONTEND=noninteractive

list_installed_packages() {
    if [ "$PKG_MANAGER" = "apt" ]; then
        dpkg-query -W -f='${Package}\n'
    else
        rpm -qa --qf '%{NAME}\n'
    fi
}

# Packages that the reset skips, with the packages that they need:
# - kernels, because a system update between two setup runs can add one
# - packages that apt or dnf refuses to remove (essential/protected). On a
#   minimal image the setup can pull in one of them, for example e2fsprogs.
list_protected_packages() {
    if [ "$PKG_MANAGER" != "apt" ]; then
        local roots
        mapfile -t roots < <(
            list_installed_packages | grep '^kernel'
            cat /etc/dnf/protected.d/*.conf 2>/dev/null
        )
        printf '%s\n' "${roots[@]}"
        "$PKG_MANAGER" -q --disablerepo='*' repoquery --installed --requires \
            --resolve --recursive --qf '%{name}\n' "${roots[@]}"
        return
    fi
    dpkg-query -W -f='${Package} ${Essential}${Protected}${Important}\n' \
        | awk '$2 ~ /yes/ || $1 ~ /^linux-(image|modules|headers)-/ {print $1}' \
        | xargs apt-cache depends --installed --recurse --no-recommends --no-suggests \
            --no-conflicts --no-breaks --no-replaces --no-enhances \
        | grep '^[a-z0-9]'
}

pm_remove() {
    if [ "$PKG_MANAGER" = "apt" ]; then
        apt purge -y -- "$@"
    else
        "$PKG_MANAGER" remove -y -- "$@"
    fi
}

pm_autoremove() {
    if [ "$PKG_MANAGER" = "apt" ]; then
        apt autoremove -y -o 'APT::NeverAutoRemove::=^linux-(image|modules|headers)-.*'
    else
        "$PKG_MANAGER" autoremove -y
    fi
}

DEV_USER="dev"
DEV_HOME="/home/$DEV_USER"
MANIFEST="/var/lib/vps-setup/installed-packages.manifest"

# ============================================================
# 1. Show what will be removed and prompt for confirmation
# ============================================================
echo ""
echo "========================================="
echo "  Reset VPS Setup"
echo "  Undo secure-vps-setup.sh"
echo "========================================="
echo ""

echo "This will remove:"
echo "  - Claude Code binary and config"
echo "  - Bashrc marker blocks added by setup"
echo "  - Go toolchain (/usr/local/go, ~/go)"
echo "  - Gradle (/opt/gradle-*)"
echo "  - Miniconda (/opt/miniconda3)"
echo "  - nvm (~/.nvm)"
echo "  - pyenv (~/.pyenv)"
echo "  - setup-github helper"
echo "  - tmux config"
echo "  - SSH keys and config (dev + root)"
echo "  - GPG agent config"
echo "  - Cron jobs (ClamAV daily, rkhunter weekly)"
echo "  - fail2ban jail config"
echo "  - firewall (ufw or firewalld) disabled"
echo "  - fd/bat/codex/yq/redis-cli symlinks, delta, jdtls"
echo "  - bun, uv (dev user)"
echo "  - package repos (Adoptium, GitHub CLI, Caddy, Microsoft)"
echo "  - Services (ClamAV, fail2ban)"

if [ -f "$MANIFEST" ]; then
    PKG_COUNT=$(wc -l < "$MANIFEST" 2>/dev/null || echo 0)
    echo "  - Installed packages from manifest ($PKG_COUNT packages)"
else
    echo "  - Installed packages: (no manifest found, will skip)"
fi

echo "  - Setup manifest (/var/lib/vps-setup)"
echo ""

read -rp "Proceed with reset? (y/N): " CONFIRM
if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
    print_warning "Aborted."
    exit 0
fi

# ============================================================
# 2. Ask about dev user deletion (separate prompt)
# ============================================================
DELETE_DEV_USER="n"
if id "$DEV_USER" &>/dev/null; then
    echo ""
    read -rp "Also delete the '$DEV_USER' user and home directory? (y/N): " DELETE_DEV_USER
fi

echo ""
print_status "Starting reset..."
echo ""

# ============================================================
# 3. Claude Code
# ============================================================
print_status "Removing Claude Code..."
rm -f /usr/local/bin/claude
if [ -d "$DEV_HOME" ]; then
    rm -rf "$DEV_HOME/.claude" "$DEV_HOME/.local/share/claude"
    rm -f "$DEV_HOME/.local/bin/claude"
fi

# ============================================================
# 4. Bashrc blocks
# ============================================================
# Remove setup blocks from both dev and root shell config.
if [ -f "$DEV_HOME/.bashrc" ]; then
    print_status "Removing setup blocks from .bashrc..."
    # Old format: everything from single marker to EOF
    sed -i '/^# --- Claude Code VPS additions ---$/,$d' "$DEV_HOME/.bashrc" 2>/dev/null || true
    # New format: START/END marker blocks
    sed -i '/# --- .* START ---/,/# --- .* END ---/d' "$DEV_HOME/.bashrc" 2>/dev/null || true
else
    print_warning "No .bashrc found — skipping"
fi

if [ -f /root/.bashrc ]; then
    print_status "Removing setup blocks from root .bashrc..."
    sed -i '/^# --- Claude Code VPS additions ---$/,$d' /root/.bashrc 2>/dev/null || true
    sed -i '/# --- .* START ---/,/# --- .* END ---/d' /root/.bashrc 2>/dev/null || true
    sed -i '/# >>> conda initialize >>>/,/# <<< conda initialize <<</d' /root/.bashrc 2>/dev/null || true
else
    print_warning "No root .bashrc found — skipping"
fi

# ============================================================
# 5. Go
# ============================================================
print_status "Removing Go..."
rm -rf /usr/local/go 2>/dev/null || true
if [ -d "$DEV_HOME" ]; then
    rm -rf "$DEV_HOME/go" 2>/dev/null || true
fi

# ============================================================
# 6. Gradle
# ============================================================
print_status "Removing Gradle..."
if [ -f /var/lib/vps-setup/manifest-meta.txt ]; then
    # shellcheck disable=SC1091
    . /var/lib/vps-setup/manifest-meta.txt
fi

if [ -n "${GRADLE_VERSION:-}" ]; then
    rm -rf "/opt/gradle-${GRADLE_VERSION}" 2>/dev/null || true
fi

# Backward-compatible cleanup for installations from older scripts
if [ ! -d "/opt/gradle-${GRADLE_VERSION:-}" ]; then
    rm -rf /opt/gradle-* 2>/dev/null || true
fi
rm -f /usr/local/bin/gradle 2>/dev/null || true

# ============================================================
# 7. nvm
# ============================================================
print_status "Removing nvm..."
if [ -d "$DEV_HOME" ]; then
    rm -rf "$DEV_HOME/.nvm" 2>/dev/null || true
fi

# ============================================================
# 7b. bun + uv
# ============================================================
print_status "Removing bun and uv..."
if [ -d "$DEV_HOME" ]; then
    rm -rf "$DEV_HOME/.bun" "$DEV_HOME/.local/share/uv"
    rm -f "$DEV_HOME"/.local/bin/{uv,uvx,env,env.fish}
    # Lines that the nvm, bun and uv installers add to the shell startup files
    for rc in .bashrc .bash_profile .profile; do
        if [ -f "$DEV_HOME/$rc" ]; then
            sed -i -e '/NVM_DIR/d' -e '/BUN_INSTALL/d' -e '/^# bun$/d' \
                -e '/^\. .*\/\.local\/bin\/env"$/d' "$DEV_HOME/$rc"
        fi
    done
fi

# ============================================================
# 8. pyenv
# ============================================================
print_status "Removing pyenv..."
if [ -d "$DEV_HOME" ]; then
    rm -rf "$DEV_HOME/.pyenv" 2>/dev/null || true
fi

# ============================================================
# 8b. Miniconda
# ============================================================
print_status "Removing Miniconda..."
rm -rf /opt/miniconda3 2>/dev/null || true
rm -f /usr/local/bin/conda 2>/dev/null || true
# Remove conda init block from .bashrc
if [ -f "$DEV_HOME/.bashrc" ]; then
    sed -i '/# >>> conda initialize >>>/,/# <<< conda initialize <<</d' "$DEV_HOME/.bashrc" 2>/dev/null || true
fi

# ============================================================
# 9. setup-github + legacy cc session manager
# ============================================================
print_status "Removing setup-github (and legacy cc if present)..."
rm -f "$DEV_HOME/.local/bin/setup-github" 2>/dev/null || true
# Legacy cleanup: previous versions shipped a 'cc' session manager
rm -f "$DEV_HOME/.local/bin/cc" 2>/dev/null || true
rm -f "$DEV_HOME/.local/share/bash-completion/completions/cc" 2>/dev/null || true
rm -rf "$DEV_HOME/.claude/cc-sessions" 2>/dev/null || true

# ============================================================
# 10. tmux config
# ============================================================
print_status "Removing tmux config..."
rm -f "$DEV_HOME/.tmux.conf" 2>/dev/null || true

# ============================================================
# 11. SSH config
# ============================================================
print_status "Removing SSH keys and config..."
rm -f "$DEV_HOME/.ssh/id_ed25519" 2>/dev/null || true
rm -f "$DEV_HOME/.ssh/id_ed25519.pub" 2>/dev/null || true
rm -f "$DEV_HOME/.ssh/agent-env" 2>/dev/null || true
rm -f "$DEV_HOME/.ssh/allowed_signers" 2>/dev/null || true
rm -f "$DEV_HOME/.ssh/config" 2>/dev/null || true
rm -f /root/.ssh/config 2>/dev/null || true

# ============================================================
# 12. GPG config
# ============================================================
print_status "Removing GPG agent config..."
rm -f "$DEV_HOME/.gnupg/gpg-agent.conf" 2>/dev/null || true

# ============================================================
# 13. Cron jobs
# ============================================================
print_status "Removing cron jobs..."
rm -f /etc/cron.daily/clamav-scan 2>/dev/null || true
rm -f /etc/cron.weekly/rkhunter-scan 2>/dev/null || true
rm -f /etc/logrotate.d/vps-security 2>/dev/null || true

# ============================================================
# 14. fail2ban
# ============================================================
print_status "Removing fail2ban jail config..."
rm -f /etc/fail2ban/jail.local 2>/dev/null || true
systemctl stop fail2ban 2>/dev/null || true
systemctl disable fail2ban 2>/dev/null || true

# ============================================================
# 15. Firewall
# ============================================================
if [ "$PKG_MANAGER" = "apt" ]; then
    print_status "Disabling UFW..."
    ufw disable 2>/dev/null || true
else
    # Stop firewalld before its rules change, and never remove the SSH rule:
    # a running (or later restarted) firewalld without it locks the user out.
    print_status "Disabling firewalld and removing script-added rules (SSH stays allowed)..."
    systemctl stop firewalld 2>/dev/null || true
    systemctl disable firewalld 2>/dev/null || true
    if command -v firewall-offline-cmd >/dev/null 2>&1; then
        FIREWALL_ZONE="${FIREWALL_ZONE:-$(firewall-offline-cmd --get-default-zone)}"
        firewall-offline-cmd --zone="$FIREWALL_ZONE" --remove-port=60000-61000/udp || true
        firewall-offline-cmd --zone="$FIREWALL_ZONE" --remove-service-from-zone=http || true
        firewall-offline-cmd --zone="$FIREWALL_ZONE" --remove-service-from-zone=https || true
    fi
fi

# ============================================================
# 16. Symlinks
# ============================================================
print_status "Removing tools and symlinks from /usr/local/bin..."
for link in fd bat codex yq redis-cli; do
    if [ -L "/usr/local/bin/$link" ]; then
        rm -f "/usr/local/bin/$link"
    fi
done
rm -f /usr/local/bin/delta /usr/local/bin/jdtls
rm -rf /opt/jdtls
rm -f /etc/needrestart/conf.d/99-vps-setup.conf

# ============================================================
# 17. Repo files
# ============================================================
if [ "$PKG_MANAGER" = "apt" ]; then
    print_status "Removing apt repos and keys..."
    rm -f /etc/apt/sources.list.d/adoptium.list 2>/dev/null || true
    rm -f /etc/apt/sources.list.d/github-cli.list 2>/dev/null || true
    rm -f /etc/apt/sources.list.d/caddy-stable.list 2>/dev/null || true
    rm -f /etc/apt/sources.list.d/microsoft-prod.list 2>/dev/null || true
    rm -f /etc/apt/keyrings/adoptium.gpg 2>/dev/null || true
    rm -f /usr/share/keyrings/githubcli-archive-keyring.gpg 2>/dev/null || true
    rm -f /usr/share/keyrings/caddy-stable-archive-keyring.gpg 2>/dev/null || true
else
    print_status "Removing dnf/yum repo files..."
    rm -f /etc/yum.repos.d/adoptium.repo 2>/dev/null || true
    rm -f /etc/yum.repos.d/gh-cli.repo 2>/dev/null || true
    rm -f /etc/yum.repos.d/caddy-stable.repo 2>/dev/null || true
    rm -f /etc/yum.repos.d/microsoft-prod*.repo 2>/dev/null || true
    rm -f /etc/pki/rpm-gpg/GPG-KEY-microsoft 2>/dev/null || true
fi

# .NET installed via dotnet-install.sh (not package repo), remove its dir + symlink
rm -rf /usr/share/dotnet 2>/dev/null || true
rm -f /usr/local/bin/dotnet 2>/dev/null || true

# ============================================================
# 18. Services
# ============================================================
print_status "Stopping and disabling services..."
for svc in fail2ban caddy; do
    systemctl stop "$svc" 2>/dev/null || true
    systemctl disable "$svc" 2>/dev/null || true
done
for svc in clamav-daemon clamd@scan clamav-freshclam; do
    systemctl stop "$svc" 2>/dev/null || true
    systemctl disable "$svc" 2>/dev/null || true
done

# ============================================================
# 19. Installed packages
# ============================================================
if [ -f "$MANIFEST" ]; then
    # Never remove a kernel or a package that was there before the setup. Skip
    # unknown and protected names too: one of them makes apt refuse the whole list.
    PRE_EXISTING="/var/lib/vps-setup/pre-existing-packages.list"
    touch "$PRE_EXISTING"
    export LC_ALL=C
    mapfile -t PACKAGES < <(
        comm -12 <(sort -u "$MANIFEST") <(list_installed_packages | sort -u) \
            | comm -23 - <({ cat "$PRE_EXISTING"; list_protected_packages; } | sort -u)
    )
    unset LC_ALL
    if [ "${#PACKAGES[@]}" -ne 0 ]; then
        print_status "Removing installed packages from manifest..."
        pm_remove "${PACKAGES[@]}" || print_error "Package removal failed — see the output above"
    else
        print_warning "Manifest is empty — skipping package removal"
    fi
else
    print_warning "No manifest at $MANIFEST — skipping package removal"
fi

# ============================================================
# 20. Dev user
# ============================================================
if [[ "$DELETE_DEV_USER" =~ ^[Yy]$ ]]; then
    print_status "Deleting user '$DEV_USER'..."
    pkill -u "$DEV_USER" 2>/dev/null || true
    userdel -r "$DEV_USER" 2>/dev/null || true
else
    print_warning "Keeping user '$DEV_USER'"
fi

# ============================================================
# 21. Manifest
# ============================================================
print_status "Removing setup manifest..."
rm -rf /var/lib/vps-setup 2>/dev/null || true

# ============================================================
# 22. Package manager autoremove
# ============================================================
print_status "Running package manager autoremove..."
pm_autoremove 2>/dev/null || true

echo ""
print_status "Reset complete."
echo ""
