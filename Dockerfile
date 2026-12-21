# Self-hosted n8n on Dockhold. n8n is distributed under the Sustainable Use
# License (see README) — this image is the upstream n8n plus a small entrypoint
# that wires it to Dockhold's port, managed Postgres, and HTTPS edge.
#
# The version and its digest are pinned, so every build runs the n8n that the
# smoke test ran against. .github/workflows/upstream.yml opens an issue when a
# newer stable version is out.
FROM n8nio/n8n:3.6.8@sha256:e58f2e66fe8f22ddc13445a3eb7bdbb9417e68fb24565fd680b1db87767ede04

USER root
COPY entrypoint.sh /dockhold-entrypoint.sh
RUN chmod +x /dockhold-entrypoint.sh
USER node

ENTRYPOINT ["/dockhold-entrypoint.sh"]
