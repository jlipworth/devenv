# Renovate plugin

The scheduled Renovate workflow uses the image in `.woodpecker/renovate.yml`.
Woodpecker supplies the token through `settings.token`. The entrypoint maps it
to Renovate's environment and runs Renovate for this repository.

To update the image, review the new upstream Renovate digest, update the
Dockerfile, and build and publish the plugin for Linux amd64. Check that the
published digest can be pulled, then coordinate its workflow and Woodpecker
secret image allowlist. Keep the existing cron restriction and test the next
scheduled Renovate run.
