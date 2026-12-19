# shellcheck shell=bash
# Layer installer module: terraform

install_terraform_support() {
    log "Installing Terraform..."

    if [[ "$DISTRO" == "arch" ]]; then
        # Arch: terraform is in official repos, terraform-ls is in AUR
        log "Installing Terraform for Arch..."
        install_packages "terraform" "ansible" "jq"
        install_aur_packages "terraform-ls"

        # Cloud provider CLIs via Brewfile (Linuxbrew)
        if is_installed "brew" && [[ -f "$GNU_DIR/brewfiles/Brewfile.terraform" ]]; then
            log "Installing cloud provider CLIs via Linuxbrew..."
            brew bundle --file="$GNU_DIR/brewfiles/Brewfile.terraform" || log "Error with Brewfile.terraform" "WARNING"
        fi

    elif [[ $OS == "Linux" ]]; then
        # Debian/Ubuntu: prefer Homebrew (no sudo needed) over HashiCorp apt repo
        if is_installed "brew"; then
            log "Installing Terraform tools via Linuxbrew (no sudo required)..."
            brew tap hashicorp/tap || log "Error adding hashicorp/tap." "WARNING"
            if brew help trust &> /dev/null; then
                log "Trusting the reviewed HashiCorp Terraform formula..."
                brew trust --formula hashicorp/tap/terraform || {
                    log "Error trusting hashicorp/tap/terraform." "ERROR"
                    return 1
                }
            fi
            brew install hashicorp/tap/terraform hashicorp/tap/terraform-ls ansible jq ||
                log "Error installing terraform/terraform-ls/ansible/jq via Linuxbrew." "WARNING"

            # Cloud provider CLIs via Brewfile
            if [[ -f "$GNU_DIR/brewfiles/Brewfile.terraform" ]]; then
                log "Installing cloud provider CLIs via Linuxbrew..."
                brew bundle --file="$GNU_DIR/brewfiles/Brewfile.terraform" || log "Error with Brewfile.terraform" "WARNING"
            fi
        else
            # Fallback: HashiCorp apt repo (requires sudo)
            if [[ "$NO_ADMIN" == "true" ]]; then
                log "NO_ADMIN=true: skipping Terraform apt-repo fallback because it requires system changes." "WARNING"
                return 0
            fi
            log "Homebrew not found, falling back to HashiCorp apt repo (requires sudo)..." "WARNING"
            if [[ ! -f /usr/share/keyrings/hashicorp-archive-keyring.gpg ]]; then
                log "Adding HashiCorp GPG key..."
                wget -qO- https://apt.releases.hashicorp.com/gpg | gpg --dearmor | sudo tee /usr/share/keyrings/hashicorp-archive-keyring.gpg > /dev/null
            fi
            DISTRO_CODENAME=$(grep -oP '(?<=VERSION_CODENAME=).+' /etc/os-release || echo "bookworm")
            if ! grep -q "https://apt.releases.hashicorp.com" /etc/apt/sources.list.d/hashicorp.list 2> /dev/null; then
                log "Adding HashiCorp apt repository for $DISTRO_CODENAME..."
                echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $DISTRO_CODENAME main" |
                    sudo tee /etc/apt/sources.list.d/hashicorp.list > /dev/null
            fi

            sudo apt-get update -qq
            _PACKAGES_UPDATED=true
            install_packages "terraform" "terraform-ls" "ansible" "jq"
        fi

    elif [[ $OS == "Darwin" ]]; then
        log "Adding HashiCorp tap to Homebrew..."
        brew tap hashicorp/tap || log "Error adding hashicorp/tap." "WARNING"

        # Homebrew 5 requires third-party tap content to be trusted. Scope the
        # trust grant to the one reviewed formula instead of trusting every
        # current and future formula in the tap or disabling trust checks.
        if brew help trust &> /dev/null; then
            log "Trusting the reviewed HashiCorp Terraform formula..."
            brew trust --formula hashicorp/tap/terraform || {
                log "Error trusting hashicorp/tap/terraform." "ERROR"
                return 1
            }
        fi

        install_packages "terraform" "terraform-ls" "ansible" "jq"

        # Cloud provider CLIs via Brewfile
        if [[ -f "$GNU_DIR/brewfiles/Brewfile.terraform" ]]; then
            log "Installing cloud provider CLIs..."
            brew bundle --file="$GNU_DIR/brewfiles/Brewfile.terraform" || log "Error with Brewfile.terraform" "WARNING"
        fi
    fi
}
