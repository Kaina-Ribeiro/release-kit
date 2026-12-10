# The GitHub runner (GitHub's own image, Ubuntu 24.04) plus the tools jobs expect that it lacks:
# xz for setup-node's downloads, zstd for actions/cache. It registers itself once (entrypoint.sh).
FROM ghcr.io/actions/actions-runner:2.339.0
USER root
RUN apt-get update \
  && apt-get install -y --no-install-recommends xz-utils zstd \
  && rm -rf /var/lib/apt/lists/* \
  && mkdir -p /state /home/runner/_work \
  && chown runner:runner /state /home/runner/_work
COPY --chmod=755 entrypoint.sh /usr/local/bin/runner-entrypoint
USER runner
ENTRYPOINT ["/usr/local/bin/runner-entrypoint"]
