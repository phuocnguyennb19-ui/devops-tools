// Build-time patch of compass-web dist/server.js (run by image/compass-web.dockerfile).
//
// The /mongo websocket proxies the browser-side driver's TCP/TLS traffic. Upstream (0.5.2) opens a socket to
// whatever host:port and socket options the browser sends: any logged-in user could reach every service on the
// container's networks (SSRF; verified 2026-12-12 against redis:6379 and openresty:8080). This patch:
//   - allows only the host:port pairs of CW_MONGO_URI (documentdb-primary:27017, documentdb-secondary:27017);
//   - drops every other client-supplied socket/TLS option (tlsInsecure, rejectUnauthorized, ca, ...), so TLS is
//     always verified against the system CAs + NODE_EXTRA_CA_CERTS.
// The build fails if the upstream code no longer matches exactly once.
'use strict';
const fs = require('fs');

const file = process.argv[2];
const src = fs.readFileSync(file, 'utf8');
const pattern = /const \{ tls: useSecureConnection, \.\.\.connectOptions \} =\s*decodeMessageWithTypeByte\(message\);/g;
const matches = src.match(pattern) || [];
if (matches.length !== 1) {
  console.error(`compass-ws-allowlist: expected 1 match in ${file}, found ${matches.length}`);
  process.exit(1);
}

const replacement = `const { tls: useSecureConnection, host: requestedHost, port: requestedPort } =
        decodeMessageWithTypeByte(message);
      // [document-db patch] proxy only to the hosts of CW_MONGO_URI, ignore client socket/TLS options.
      // mongoURIs holds ConnectionString objects (mongodb-connection-string-url): .hosts = ['host:port', ...].
      const allowedTargets = new Set(
        mongoURIs.flatMap((cs) =>
          ((cs && cs.hosts) || []).map((h) => (/:\\d+$/.test(h) ? h : h + ':27017'))
        )
      );
      const connectOptions = { host: String(requestedHost), port: Number(requestedPort) };
      if (!allowedTargets.has(connectOptions.host + ':' + connectOptions.port)) {
        request.log.warn(
          'rejected proxy target %s:%s (not in CW_MONGO_URI)',
          connectOptions.host,
          connectOptions.port
        );
        socket.close(1008);
        return;
      }`;

fs.writeFileSync(file, src.replace(pattern, replacement));
console.log('compass-ws-allowlist: patched ' + file);
