#!/bin/sh
# One-shot run by the documentdb-init service on every `docker compose up`, safe to rerun:
#   1. rs.initiate on the primary if the replica set has no config yet (primary priority 2, secondary 1, arbiter)
#   2. wait for a writable primary
#   3. create the service users, or reset their password and roles from the secret files (rotating a file only
#      needs a rerun):
#        compass  Compass Web; COMPASS_ACCESS=read (default: readAnyDatabase) or readwrite
#        backup   scripts/backup.sh (mongodump --oplog): built-in role "backup" only
#        $DOCUMENTDB_PEERDB_USER  PeerDB source (../peerdb): readAnyDatabase + clusterMonitor; empty = not created
# Passwords are read from the mounted secrets inside mongosh: they never appear on a command line.
set -eu

: "${DOCUMENTDB_ROOT_USER:?}" "${DOCUMENTDB_REPLSET:?}"
case "${COMPASS_ACCESS:-read}" in
  read | readwrite) ;;
  *) echo "documentdb-rs-init: COMPASS_ACCESS must be read or readwrite" >&2; exit 2 ;;
esac
# ensureUser resets password and roles: never let this name hit another account.
case "${DOCUMENTDB_PEERDB_USER:-}" in
  "$DOCUMENTDB_ROOT_USER" | compass | backup)
    echo "documentdb-rs-init: DOCUMENTDB_PEERDB_USER must not be the root user, compass or backup" >&2; exit 2 ;;
esac

exec mongosh --quiet --norc --tls --tlsCAFile /run/secrets/documentdb_tls_ca --host documentdb-primary:27017 --eval '
const fs = require("fs");
const secret = (name) => fs.readFileSync("/run/secrets/" + name, "utf8").trim();
const admin = db.getSiblingDB("admin");
admin.auth(process.env.DOCUMENTDB_ROOT_USER, secret("documentdb_root_password"));

let initiated = true;
try {
  rs.status();
} catch (e) {
  if (e.codeName !== "NotYetInitialized") throw e;
  initiated = false;
}
if (initiated) {
  print("replica set already initiated");
} else {
  rs.initiate({
    _id: process.env.DOCUMENTDB_REPLSET,
    members: [
      { _id: 0, host: "documentdb-primary:27017", priority: 2 },
      { _id: 1, host: "documentdb-secondary:27017", priority: 1 },
      { _id: 2, host: "documentdb-arbiter:27017", arbiterOnly: true },
    ],
  });
  print("replica set " + process.env.DOCUMENTDB_REPLSET + " initiated");
}

for (let i = 0; i < 60 && !db.hello().isWritablePrimary; i++) sleep(1000);
if (!db.hello().isWritablePrimary) throw new Error("documentdb-primary is not a writable primary after 60s");

const ensureUser = (user, secretName, roles) => {
  const pwd = secret(secretName);
  if (admin.getUser(user)) {
    admin.updateUser(user, { pwd: pwd, roles: roles });
    print("user " + user + " updated");
  } else {
    admin.createUser({ user: user, pwd: pwd, roles: roles });
    print("user " + user + " created");
  }
};
const compassRoles = process.env.COMPASS_ACCESS === "readwrite"
  ? ["readWriteAnyDatabase", "dbAdminAnyDatabase", "clusterMonitor"]
  : ["readAnyDatabase", "clusterMonitor"];
ensureUser("compass", "documentdb_compass_password", compassRoles.map((r) => ({ role: r, db: "admin" })));
ensureUser("backup", "documentdb_backup_password", [{ role: "backup", db: "admin" }]);
if (process.env.DOCUMENTDB_PEERDB_USER) {
  ensureUser(process.env.DOCUMENTDB_PEERDB_USER, "documentdb_peerdb_password",
    ["readAnyDatabase", "clusterMonitor"].map((r) => ({ role: r, db: "admin" })));
}
'
