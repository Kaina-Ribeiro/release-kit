# The GitHub runner (GitHub's own image, Ubuntu 24.04) plus the tools jobs expect that it lacks:
# xz for setup-node's downloads, zstd for actions/cache. It registers itself once (entrypoint.sh).
FROM ghcr.io/actions/actions-runner:2.339.0
USER root
RUN apt-get update \
  && apt-get install -y --no-install-recommends xz-utils zstd \
  && rm -rf /var/lib/apt/lists/* \
  && mkdir -p /state /turns /home/runner/_work \
  && chown runner:runner /state /turns /home/runner/_work
COPY --chmod=755 entrypoint.sh /usr/local/bin/runner-entrypoint
COPY --chmod=755 turn.sh /usr/local/bin/turn.sh
# The runner's hooks take a script's path, without arguments.
RUN for w in take give; do printf '#!/bin/bash\nexec /usr/local/bin/turn.sh %s\n' $w >/usr/local/bin/turn-$w.sh; done \
  && chmod 755 /usr/local/bin/turn-*.sh
USER runner
ENTRYPOINT ["/usr/local/bin/runner-entrypoint"]
