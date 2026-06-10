// Generates dat/config.json at runtime from environment variables, so no
// CouchDB credentials are baked into the image. Parsing via `new URL()` and
// `JSON.stringify` keeps password escaping correct.
//
//   COUCH_URL   http://user:pass@host:port  (required) — CouchDB endpoint + creds
//   DB_NAME     CouchDB database to sync     (default: obsidiannotes)
//   STORAGE_DIR storage peer baseDir         (default: data/vault/)
const couchUrl = Deno.env.get("COUCH_URL");
if (!couchUrl) {
    console.error("COUCH_URL is required");
    Deno.exit(1);
}
const u = new URL(couchUrl);
const db = Deno.env.get("DB_NAME") ?? "obsidiannotes";
const storageDir = Deno.env.get("STORAGE_DIR") ?? "data/vault/";

const cfg = {
    peers: [
        {
            type: "couchdb",
            name: "couch",
            group: "main",
            url: `${u.protocol}//${u.host}`,
            database: db,
            username: decodeURIComponent(u.username),
            password: decodeURIComponent(u.password),
            passphrase: "",
            obfuscatePassphrase: "",
            baseDir: "",
            useRemoteTweaks: true,
        },
        {
            type: "storage",
            name: "fs",
            group: "main",
            baseDir: storageDir,
            scanOfflineChanges: true,
            useChokidar: true,
        },
    ],
};

await Deno.writeTextFile("dat/config.json", JSON.stringify(cfg, null, 2));
console.log(`config.json generated — db=${db} url=${u.protocol}//${u.host} storage=${storageDir}`);
