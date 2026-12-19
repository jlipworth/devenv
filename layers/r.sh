# shellcheck shell=bash
# Layer installer module: r

# Linuxbrew R is built with Homebrew GCC, but its Makeconf names plain gcc/g++,
# which resolve to the host compiler when packages are built. An older host GCC
# cannot compile R's headers (Debian bookworm's GCC 12 rejects R >= 4.6's C23
# `enum : int`), so point R package builds at Homebrew GCC via ~/.R/Makevars.
# A Makevars the user wrote by hand is left alone.
configure_r_brew_compiler() {
    local makevars="$HOME/.R/Makevars"
    local marker="# Managed by GNU_files install_r_support"
    local brew_gcc brew_gxx
    brew_gcc="$(find "$(brew --prefix gcc 2> /dev/null)/bin" -maxdepth 1 -name 'gcc-[0-9]*' 2> /dev/null | sort -V | tail -n 1)"
    if [[ -z "$brew_gcc" ]]; then
        log "Homebrew GCC not found; R packages will build with the host compiler." "WARNING"
        return 0
    fi
    brew_gxx="${brew_gcc%/gcc-*}/g++-${brew_gcc##*/gcc-}"
    if [[ -s "$makevars" ]] && [[ "$(head -n 1 "$makevars")" != "$marker" ]]; then
        log "Keeping existing $makevars; set CC=$brew_gcc there if R packages fail to compile." "WARNING"
        return 0
    fi
    mkdir -p "$HOME/.R"
    printf '%s\nCC=%s\nCXX=%s\nCXX11=%s\nCXX14=%s\nCXX17=%s\nCXX20=%s\n' \
        "$marker" "$brew_gcc" "$brew_gxx" "$brew_gxx" "$brew_gxx" "$brew_gxx" "$brew_gxx" > "$makevars"
    log "Using Homebrew compiler $brew_gcc for R package builds ($makevars)."
}

install_r_support() {
    log "Installing R tools for ESS..."
    local r_available=false
    local using_linuxbrew=false

    # On Linux with admin rights, prefer distro R so Debian/Ubuntu can install
    # prebuilt Posit P3M binaries instead of pouring Linuxbrew's full toolchain
    # and compiling languageserver from source. Use Linuxbrew R under NO_ADMIN
    # (or unsupported Linux distros).
    if [[ "$OS" == "Linux" ]] && { no_admin_mode || [[ "$DISTRO" != "debian" && "$DISTRO" != "arch" ]]; }; then
        if is_installed "brew"; then
            using_linuxbrew=true
            log "Installing R via Homebrew/Linuxbrew..."
            # languageserver's deps fs and xml2 link libuv and libxml2. Install R and
            # both native deps in a single Homebrew call.
            brew install r libuv libxml2 || log "Error installing R/libuv/libxml2 via Homebrew." "WARNING"
        elif no_admin_mode; then
            log "NO_ADMIN=true and Homebrew is not available: skipping system R installation." "WARNING"
            log "Install Linuxbrew R first, then rerun this target to configure languageserver in your user library." "WARNING"
        fi
    elif [[ "$OS" == "Darwin" ]]; then
        install_packages "r"
    elif [[ "$DISTRO" == "arch" ]]; then
        # Arch: r package includes development files
        install_packages "r" "curl" "openssl" "libxml2"
    else
        # Debian/Ubuntu
        install_packages "r-base" "r-base-dev" "libcurl4-openssl-dev" "libssl-dev" "libxml2-dev"
    fi

    if command -v Rscript > /dev/null 2>&1; then
        log "Ensuring the R languageserver package is installed..."
        if [[ "$using_linuxbrew" == "true" ]]; then
            configure_r_brew_compiler
            local brew_prefix
            brew_prefix="$(brew --prefix)"
            export PKG_CONFIG_PATH="$(brew --prefix libxml2)/lib/pkgconfig:$brew_prefix/lib/pkgconfig:$brew_prefix/share/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
        fi

        # Parallelize R package compilation across independent packages (Ncpus)
        # and within large C/C++ packages like stringi/fs/xml2 (MAKEFLAGS).
        local ncpus r_ncpus make_jobs
        ncpus="$(get_nproc)"
        r_ncpus="$ncpus"
        make_jobs=1
        if ((ncpus >= 4)); then
            r_ncpus=$((ncpus / 2))
            ((r_ncpus > 4)) && r_ncpus=4
            make_jobs=$((ncpus / r_ncpus))
            ((make_jobs > 4)) && make_jobs=4
        fi

        # On Debian/Ubuntu with distro R (non-Linuxbrew), try Posit Public Package
        # Manager prebuilt binaries first, falling back to CRAN source.
        local r_repos='c("https://cloud.r-project.org")'
        if [[ "$DISTRO" == "debian" && "$using_linuxbrew" != "true" && -r /etc/os-release ]]; then
            local codename
            codename="$(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release | tr -d '"' | head -n 1)"
            if [[ -n "$codename" ]]; then
                r_repos="c(\"https://packagemanager.posit.co/cran/__linux__/${codename}/latest\", \"https://cloud.r-project.org\")"
            fi
        fi

        # Create user library, register it on .libPaths() for this session (R
        # omits R_LIBS_USER from .libPaths() when the dir did not exist at
        # startup), set HTTPUserAgent so Posit P3M serves binaries when
        # available, install languageserver in parallel if missing, and verify
        # it actually loads (install.packages() only warns on build errors).
        # For distro R on Linux, keep /usr/bin ahead of Linuxbrew so system gcc
        # uses matching system binutils rather than Linuxbrew's newer-glibc `as`.
        local r_path="$PATH"
        if [[ "$OS" == "Linux" && "$using_linuxbrew" != "true" ]]; then
            r_path="/usr/bin:/bin:$PATH"
        fi
        if PATH="$r_path" MAKEFLAGS="${MAKEFLAGS:-"-j${make_jobs}"}" Rscript -e "
            options(HTTPUserAgent = sprintf('R/%s R (%s)', getRversion(), paste(getRversion(), R.version['platform'], R.version['arch'], R.version['os'])))
            lib <- Sys.getenv('R_LIBS_USER')
            dir.create(lib, showWarnings = FALSE, recursive = TRUE)
            .libPaths(unique(c(lib, .libPaths())))
            if (!requireNamespace('languageserver', quietly = TRUE)) {
                install.packages('languageserver', repos = ${r_repos}, lib = lib, Ncpus = ${r_ncpus}L)
            }
            quit(status = if (requireNamespace('languageserver', quietly = TRUE)) 0L else 1L)
        "; then
            r_available=true
        else
            log "R is installed, but the languageserver package failed to install (see the compiler output above)." "ERROR"
            return 1
        fi
    else
        if [[ "$OS" == "Linux" ]] && no_admin_mode && ! is_installed "brew"; then
            log "R support partially configured: user-library setup was skipped because no usable R installation is available in user space yet." "WARNING"
            return 0
        fi
        log "Rscript not found on PATH after R installation." "ERROR"
        return 1
    fi

    if [[ "$r_available" == "true" ]]; then
        log "R support installed/configured successfully." "SUCCESS"
    fi
}
