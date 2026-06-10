FROM denoland/deno:2.3.1

WORKDIR /app

VOLUME /app/dat
VOLUME /app/data

COPY . .

# Deno 2.x: `-A` is incompatible with `--allow-import=<hosts>`, and the project
# imports `trystero` from github.com (outside the default allowed import hosts),
# so install/cache must whitelist the hosts explicitly.
ARG DENO_IMPORTS=github.com:443,raw.githubusercontent.com:443,jsr.io:443,esm.sh:443,deno.land:443
RUN deno install --allow-import=${DENO_IMPORTS}
RUN deno cache --allow-import=${DENO_IMPORTS} main.ts gen-config.ts

# Entry point generates dat/config.json from env (COUCH_URL/DB_NAME) then runs.
ENTRYPOINT ["sh", "docker-entrypoint.sh"]
