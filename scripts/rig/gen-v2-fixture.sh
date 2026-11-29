#!/bin/sh
# Write the files the schema 2 answers point at into a 9p share directory.
#
#   gen-v2-fixture.sh <share-dir>
#
# The live medium mounts the share at /repo, so the answers name these as
# /repo/...  The pre-install script prints a marker to the console (the
# transcript is the evidence: the live environment does not survive), and the
# post-install script leaves one inside the target, where the host can read it
# back off the disk.
set -eu
DIR=${1:?usage: gen-v2-fixture.sh share-dir}
mkdir -p "$DIR"

# A self-signed certificate, so that build-ca-bundle has something real to
# concatenate.  Nothing here trusts it; the test is that the bundle carries it.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
  -keyout "$DIR/ca-key.pem" -out "$DIR/ca.pem" \
  -subj "/CN=gradus-test-ca" >/dev/null 2>&1
rm -f "$DIR/ca-key.pem"

printf 'placed by the answers file\n' > "$DIR/marker.txt"

cat > "$DIR/pre.sh" <<'PREEOF'
#!/bin/sh
echo GRADUS-PRE-INSTALL-RAN
PREEOF

cat > "$DIR/post.sh" <<'POSTEOF'
#!/bin/sh
echo GRADUS-POST-INSTALL-RAN
echo ran > /etc/gradus-post-marker
POSTEOF

chmod +x "$DIR/pre.sh" "$DIR/post.sh"
ls -la "$DIR"
