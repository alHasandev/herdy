#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

DRY_RUN=0
USER_INSTALL=0
REBUILD=0
SETUP_DNS=0
FORCE_DNS=0
TLD="test"
DNS_PORT="10053"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --user)
            USER_INSTALL=1
            shift
            ;;
        --rebuild)
            REBUILD=1
            shift
            ;;
        --setup-dns)
            SETUP_DNS=1
            shift
            ;;
        --force-dns)
            FORCE_DNS=1
            SETUP_DNS=1
            shift
            ;;
        -h|--help)
            cat << 'EOF'
Herdy Installer (idempotent — skips dependencies that are already installed)

USAGE:
  ./scripts/install.sh [OPTIONS]

OPTIONS:
  --dry-run     Show what would be installed/skipped without making changes
  --user        Install Herdy.app into ~/Applications instead of /Applications
  --rebuild     Force rebuild of dist/Herdy.app before installing
  --setup-dns   Configure /etc/resolver/test (skips if external resolver exists)
  --force-dns   Overwrite /etc/resolver/test even if already configured elsewhere
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

find_brew() {
    for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [[ -x "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    command -v brew 2>/dev/null || true
}

find_caddy() {
    for candidate in /opt/homebrew/bin/caddy /usr/local/bin/caddy; do
        if [[ -x "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    command -v caddy 2>/dev/null || true
}

find_php_fpm() {
    for pattern in /opt/homebrew/opt/php*/sbin/php-fpm /usr/local/opt/php*/sbin/php-fpm; do
        for candidate in $pattern; do
            if [[ -x "$candidate" ]]; then
                echo "$candidate"
                return 0
            fi
        done
    done
    command -v php-fpm 2>/dev/null || true
}

BREW_BIN="$(find_brew)"
CADDY_BIN="$(find_caddy)"
PHP_FPM_BIN="$(find_php_fpm)"

MISSING_FORMULAS=()

if [[ -n "$CADDY_BIN" ]]; then
    echo "[OK] Caddy already installed at $CADDY_BIN — skipping."
else
    echo "[MISSING] Caddy not found — queued for installation."
    MISSING_FORMULAS+=("caddy")
fi

if [[ -n "$PHP_FPM_BIN" ]]; then
    echo "[OK] PHP-FPM already installed at $PHP_FPM_BIN — skipping."
else
    echo "[MISSING] PHP-FPM not found — queued for installation."
    MISSING_FORMULAS+=("php")
fi

if [[ ${#MISSING_FORMULAS[@]} -gt 0 ]]; then
    if [[ -z "$BREW_BIN" ]]; then
        echo "ERROR: Homebrew is required to install missing packages (${MISSING_FORMULAS[*]})." >&2
        echo "Install Homebrew first: https://brew.sh" >&2
        exit 1
    fi

    if [[ $DRY_RUN -eq 1 ]]; then
        echo "[DRY-RUN] Would run: HOMEBREW_NO_AUTO_UPDATE=1 $BREW_BIN install ${MISSING_FORMULAS[*]}"
    else
        echo "Installing missing requirements via Homebrew: ${MISSING_FORMULAS[*]}..."
        HOMEBREW_NO_AUTO_UPDATE=1 "$BREW_BIN" install "${MISSING_FORMULAS[@]}"
    fi
else
    echo "[OK] All Homebrew requirements already present."
fi

if [[ $USER_INSTALL -eq 1 ]]; then
    TARGET_APP_DIR="$HOME/Applications/Herdy.app"
else
    TARGET_APP_DIR="/Applications/Herdy.app"
fi

if [[ -d /opt/homebrew/bin ]]; then
    CLI_LINK_DIR="/opt/homebrew/bin"
else
    CLI_LINK_DIR="/usr/local/bin"
fi

if [[ ! -d "$ROOT_DIR/dist/Herdy.app" || $REBUILD -eq 1 ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "[DRY-RUN] Would build dist/Herdy.app via ./scripts/bundle-app.sh"
    else
        "$ROOT_DIR/scripts/bundle-app.sh"
    fi
else
    echo "[OK] Using existing bundle at $ROOT_DIR/dist/Herdy.app (pass --rebuild to force rebuild)."
fi

if [[ $DRY_RUN -eq 1 ]]; then
    echo "[DRY-RUN] Would install Herdy.app -> $TARGET_APP_DIR"
    echo "[DRY-RUN] Would link CLI herdy -> $CLI_LINK_DIR/herdy"
else
    mkdir -p "$(dirname "$TARGET_APP_DIR")"
    rm -rf "$TARGET_APP_DIR"
    cp -R "$ROOT_DIR/dist/Herdy.app" "$TARGET_APP_DIR"
    echo "[OK] Installed Herdy.app to $TARGET_APP_DIR"

    if [[ -w "$CLI_LINK_DIR" ]]; then
        ln -sf "$TARGET_APP_DIR/Contents/Resources/herdy" "$CLI_LINK_DIR/herdy"
        echo "[OK] Linked CLI: $CLI_LINK_DIR/herdy"
    else
        echo "[INFO] $CLI_LINK_DIR is not writable without sudo; run:"
        echo "       sudo ln -sf \"$TARGET_APP_DIR/Contents/Resources/herdy\" \"$CLI_LINK_DIR/herdy\""
    fi
fi

if [[ $SETUP_DNS -eq 1 ]]; then
    RESOLVER_FILE="/etc/resolver/$TLD"
    if [[ -f "$RESOLVER_FILE" ]] && grep -q "127.0.0.1" "$RESOLVER_FILE" && grep -q "port $DNS_PORT" "$RESOLVER_FILE"; then
        echo "[OK] $RESOLVER_FILE already configured for Herdy — skipping."
    elif [[ -f "$RESOLVER_FILE" && $FORCE_DNS -eq 0 ]]; then
        echo "[SKIP] $RESOLVER_FILE already exists (another DNS server, e.g. Herd). Re-run with --force-dns to overwrite."
    else
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "[DRY-RUN] Would write $RESOLVER_FILE (nameserver 127.0.0.1, port $DNS_PORT)"
        else
            sudo mkdir -p /etc/resolver
            printf "nameserver 127.0.0.1\nport %s\n" "$DNS_PORT" | sudo tee "$RESOLVER_FILE" >/dev/null
            echo "[OK] Configured $RESOLVER_FILE"
        fi
    fi
fi

echo ""
echo "Done! Launch Herdy with: open \"$TARGET_APP_DIR\""
