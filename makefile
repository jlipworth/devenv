# Makefile for JAL Emacs Installation

.PHONY: spacemacs prereq-layers-all editor-symlinks editor system-prereq node-manual \
        shell-layer git-layer yaml markdown completion vimscript elisp \
        latex python python-env r c_cpp sql js html_css docker kubernetes ocaml terraform rust swift ai-tools ai-notifications-native claude-settings \
        latex_tooling latex_distribution \
        cli_tools cli_tools_core cli_tools_system step-cli starship syntax-highlighting update-deps \
        full-setup verify-fonts noadmin-setup macos-ci-setup macos-ci-preflight macos-ci-provision help neovim neovim-source neovim-package neovim-test windows-terminal-tooling

# Default target to install all prerequisite layers
prereq-layers-all: editor shell-layer git-layer yaml markdown completion vimscript elisp latex python r c_cpp sql js html_css docker kubernetes ocaml terraform rust swift ai-tools

cli_tools:
	@echo "Installing CLI tools only..."
	@./prereq_packages.sh install_cli_tools

cli_tools_core:
	@echo "Installing core CLI tools..."
	@./prereq_packages.sh install_cli_tools_core

cli_tools_system:
	@echo "Installing CLI system-integration extras..."
	@./prereq_packages.sh install_cli_tools_system

step-cli:
	@echo "Installing the generic Smallstep CLI..."
	@./prereq_packages.sh install_step_cli

starship:
	@echo "Installing Starship prompt..."
	@./prereq_packages.sh install_starship

syntax-highlighting:
	@echo "Installing shell syntax highlighting..."
	@./prereq_packages.sh install_syntax_highlighting

spacemacs:
	@./prereq_packages.sh install_spacemacs_dotfile
	@echo "Triggering spacemacs build script..."
	@./build_emacs30.sh

# Editor config symlinks (early foundation step)
editor-symlinks:
	@echo "Creating editor symlinks..."
	@./prereq_packages.sh install_editor_symlinks

# Editor fonts and vim-plug
editor:
	@echo "Installing editor fonts and vim-plug..."
	@./prereq_packages.sh install_editor_prereqs

verify-fonts:
	@python3 ./bundled_fonts.py verify $(if $(filter true,$(CI)),--skip-icons,)


# System prerequisite installations (batched in one shell invocation to share
# package-index refresh and avoid repeated shell/nvm bootstrap overhead)
system-prereq:
	@echo "Installing general system prerequisites..."
	@./prereq_packages.sh \
		install_wsl_utils \
		install_homebrew \
		install_cli_tools \
		install_git_credential \
		install_askpass \
		install_nodejs

# Need to see if wsl path adjustment is really what is wanted
# @./prereq_packages.sh setup_wsl_config
node-manual:
	@echo "Installing node and npm only..."
	@./prereq_packages.sh install_nodejs

# Layers prerequisites
shell-layer:
	@echo "Installing shell-layer prerequisites..."
	@./prereq_packages.sh install_shell_prereqs

git-layer:
	@echo "Installing git-layer prerequisites..."
	@./prereq_packages.sh install_git_prereqs

yaml:
	@echo "Installing YAML language server..."
	@./prereq_packages.sh install_yaml_support

markdown:
	@echo "Installing Markdown support..."
	@./prereq_packages.sh install_markdown_support

completion:
	@echo "Creating Yasnippet symbolic link..."
	@./prereq_packages.sh create_snippet_symlink

vimscript:
	@echo "Installing Vimscript language server..."
	@./prereq_packages.sh install_vimscript_lsp

elisp:
	@echo "Installing Emacs Lisp tools..."
	@./prereq_packages.sh install_elisp_support

latex:
	@echo "Installing LaTeX tools..."
	@./prereq_packages.sh install_latex_tools

latex_tooling:
	@echo "Installing LaTeX editor/tooling support..."
	@./prereq_packages.sh install_latex_tooling

latex_distribution:
	@echo "Installing LaTeX distribution support..."
	@./prereq_packages.sh install_latex_distribution

python:
	@echo "Installing Python tools..."
	@./prereq_packages.sh install_python_prereqs

python-env:
	@echo "Installing Python environment (uv)..."
	@./prereq_packages.sh install_python_env

r:
	@echo "Installing R/ESS prerequisites..."
	@./prereq_packages.sh install_r_support

c_cpp:
	@echo "Installing C/C++ prerequisites..."
	@./prereq_packages.sh install_c_cpp_prereqs

sql:
	@echo "Installing SQL tools..."
	@./prereq_packages.sh install_sql_tools

js:
	@echo "Installing JavaScript language server..."
	@./prereq_packages.sh install_js_tools

html_css:
	@echo "Installing HTML and CSS language servers..."
	@./prereq_packages.sh install_html_css_support

docker:
	@echo "Installing Docker and related tools..."
	@./prereq_packages.sh install_docker_support

kubernetes:
	@echo "Installing Kubernetes tools..."
	@./prereq_packages.sh install_kubernetes_support

ocaml:
	@echo "Installing OCaml and Opam..."
	@./prereq_packages.sh install_ocaml_support

terraform:
	@echo "Installing Terraform..."
	@./prereq_packages.sh install_terraform_support

rust:
	@echo "Installing Rust development tools..."
	@./prereq_packages.sh install_rust_support

swift:
	@echo "Installing Swift development tools..."
	@./prereq_packages.sh install_swift_support

ai-tools:
	@echo "Installing AI coding assistant tools..."
	@./prereq_packages.sh install_ai_tools

ai-notifications-native:
	@python3 bin/use-native-ai-notifications

claude-settings:
	@python3 bin/claude-settings-defaults

neovim:
	@echo "Installing Neovim and configuring LazyVim..."
	@./prereq_packages.sh install_neovim

neovim-source:
	@echo "Building Neovim from source and configuring LazyVim..."
	@./prereq_packages.sh install_neovim_source

neovim-package:
	@echo "Installing Neovim and configuring LazyVim via package/download path..."
	@NEOVIM_INSTALL_MODE=package ./prereq_packages.sh install_neovim

neovim-test:
	@echo "Running headless Neovim Lua specs..."
	@./tests/nvim/run_nvim_tests.sh

windows-terminal-tooling:
	@echo "Installing Windows-side psmux + Alacritty tooling from WSL..."
	@bash ./bin/install-windows-terminal-tooling-from-wsl.sh

# Update dependencies after Renovate MRs
update-deps:
	@echo "Updating all dependencies from git..."
	@./update_dependencies.sh

# Sequential setup of foundations, followed by the default editor/runtime
# environment needed on a primary machine.
full-setup:
	@echo "Starting sequential foundations..."
	@$(MAKE) editor-symlinks
	@$(MAKE) system-prereq
	@echo "Foundations complete. Starting sequential layer installation..."
	@$(MAKE) prereq-layers-all
	@$(MAKE) python-env
	@$(MAKE) neovim
	@$(MAKE) spacemacs
	@$(MAKE) verify-fonts
	@echo "Completed full system setup."

# NO_ADMIN selects the package path for Neovim unless NEOVIM_INSTALL_MODE
# explicitly requests a source build with the user's available toolchain.
noadmin-setup:
	@NO_ADMIN=true $(MAKE) full-setup

# Native macOS CI runs through a guard wrapper. It uses a disposable HOME and
# refuses package-manager or sudo changes to the runner host.
macos-ci-setup:
	@./ci/macos-full-setup.sh

macos-ci-preflight:
	@./ci/macos-full-setup.sh --preflight

macos-ci-provision:
	@./ci/macos-full-setup.sh --provision

# Help target
help:
	@echo "JAL Emacs Installation Makefile"
	@echo ""
	@echo "Main targets:"
	@echo "  full-setup        - Complete system setup (linking + system + all layers + Python, Neovim, and Spacemacs)"
	@echo "  noadmin-setup     - Full setup without sudo (skips system packages)"
	@echo "  macos-ci-setup    - Isolated native macOS full setup + Spacemacs smoke"
	@echo "  macos-ci-preflight - Check the runner's preinstalled macOS prerequisites"
	@echo "  macos-ci-provision - Install missing runner prerequisites (as the Homebrew owner)"
	@echo "  spacemacs         - Build Emacs 30.2 from source + install Spacemacs"
	@echo "  editor-symlinks   - Create symlinks for .vimrc, .rustfmt.toml and .spacemacs"
	@echo "  system-prereq     - Install system packages (git, nodejs, CLI tools)"
	@echo "  prereq-layers-all - Install all language server prerequisites"
	@echo ""
	@echo "Environment variables:"
	@echo "  NO_ADMIN=true     - Prefix any target to skip sudo-requiring steps"
	@echo "                      (e.g. NO_ADMIN=true make latex)"
	@echo ""
	@echo "Language layers:"
	@echo "  python      - Python LSP, debugpy, linters"
	@echo "  python-env  - uv package manager + global tools"
	@echo "  c_cpp       - clangd/LLVM for C/C++"
	@echo "  js          - TypeScript, Prettier, ESLint"
	@echo "  elisp       - Eask for Emacs Lisp package tooling"
	@echo "  sql         - sqls language server"
	@echo "  latex       - texlab, TeXLive/MacTeX"
	@echo "  docker      - dockerfile-language-server, hadolint"
	@echo "  kubernetes  - kubectl, kubelogin, argocd, k9s, kubectx, stern"
	@echo "  ocaml       - OCaml + opam + merlin"
	@echo "  terraform   - terraform, terraform-ls"
	@echo "  rust        - rust-analyzer, cargo tools"
	@echo "  swift       - Swift toolchain + sourcekit-lsp"
	@echo "  r           - R/ESS support"
	@echo ""
	@echo "Other targets:"
	@echo "  editor          - Install fonts and vim-plug"
	@echo "  cli_tools       - Install general CLI tools only (core + system extras unless NO_ADMIN=true)"
	@echo "  cli_tools_core  - Install core user-space CLI tools"
	@echo "  cli_tools_system - Install optional CLI system-integration extras"
	@echo "  latex_tooling   - Install LaTeX editor/tooling support"
	@echo "  latex_distribution - Install LaTeX distribution support"
	@echo "  starship        - Install Starship prompt with Ayu Mirage config"
	@echo "  syntax-highlighting - Install shell syntax highlighting (blesh/zsh-syntax-highlighting)"
	@echo "  update-deps     - Update dependencies after Renovate PRs"
	@echo "  neovim          - Install Neovim + LazyVim (package under NO_ADMIN, source otherwise)"
	@echo "  neovim-source   - Explicit source-build alias for pinned Neovim + LazyVim"
	@echo "  neovim-package  - Install Neovim + LazyVim using a package or release download"
	@echo "  neovim-test     - Run the headless Neovim Lua specs in tests/nvim"
	@echo "  windows-terminal-tooling - From WSL, install Windows-side psmux + Alacritty config"
