FROM docker.io/renovate/renovate@sha256:fee4fdbe137e25cfaa5f4a53f6be4869afae9fd6e32dc94c8855554d8f020f89

LABEL org.opencontainers.image.source="https://github.com/jlipworth/devenv"
COPY --chmod=0755 entrypoint.sh /usr/local/bin/devenv-renovate
ENTRYPOINT ["/usr/local/bin/devenv-renovate"]
CMD []
