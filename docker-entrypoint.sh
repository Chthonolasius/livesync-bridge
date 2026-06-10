#!/bin/sh
# Generate dat/config.json from env, then run the bridge. Deno permissions are
# explicit (cannot combine -A with --allow-import=<hosts>); --location is needed
# because the code uses localStorage. Extra args (e.g. --reset) are forwarded.
set -e

FLAGS="--allow-read --allow-write --allow-net --allow-env --allow-sys --allow-run --allow-import=github.com:443,raw.githubusercontent.com:443,jsr.io:443,esm.sh:443,deno.land:443"

deno run $FLAGS gen-config.ts
exec deno run $FLAGS --location http://localhost/ main.ts "$@"
