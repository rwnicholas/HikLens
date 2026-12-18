#!/bin/sh
set -eu
export LD_LIBRARY_PATH="/app/lib/hiklens/lib:/app/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec /app/lib/hiklens/hiklens "$@"
