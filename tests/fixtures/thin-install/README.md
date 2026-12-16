# Thin-install fixtures

`build-thin-snapshot.sh <repo-root> <dest-dir> <version> [sha]` builds, in
`<dest-dir>`, a bare git repo holding ONLY the distributable path
(`plugins/silver-bullet` from HEAD, symlinks materialised, version-stamped to
`<version>`), tagged `v<version>`, and prints `<bare-path> <tag> <sha>
<version>`. Passing a fourth argument forges the printed sha (the manifest
then pins a commit the remote does not hold). `build-marketplace.sh` builds
the fake `alo-labs/agent-plugins` marketplace repo whose Claude and Codex
manifests point at that bare repo by `file://` URL, ref and sha.

Consumers copy this directory into their temp dir and run both builders
there; nothing here touches the real home or the network.
