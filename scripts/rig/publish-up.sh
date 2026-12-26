#!/bin/sh
# A self-hosted substitute server for one cell: guix publish behind TLS, with a
# private CA and a builder key of its own.
#
#   publish-up.sh start DIR   -> DIR/ca.pem, DIR/cache.pub, services on 8443
#   publish-up.sh stop  DIR
#
# Nothing here is fleet material: the CA, the server certificate and the signing
# key are generated into DIR, so a release test proves the installer against a
# cache it made itself, and anybody can run it.  TLS is terminated by socat
# because `guix publish` speaks plain HTTP.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
ACTION=${1:?usage: publish-up.sh start|stop DIR}
DIR=${2:?usage: publish-up.sh start|stop DIR}
PORT=${CACHE_PORT:-8443}
BEHIND=${CACHE_BEHIND:-8181}
mkdir -p "$DIR"

case $ACTION in
  start)
    rm -rf "$DIR/ca.pem" "$DIR/cache.pub" "$DIR/publish.log" "$DIR/socat.log"
    mkdir -p "$DIR/home"

    # The rig owns these ports: a server left behind by an earlier run would
    # answer the readiness check with its own certificate, and the cell would
    # fail looking exactly like a cache the installer cannot use.
    pkill -f "OPENSSL-LISTEN:$PORT" 2>/dev/null || true
    pkill -f "guix publish --port=$BEHIND" 2>/dev/null || true
    sleep 2

    cat > "$DIR/ca.tmpl" <<EOF
cn = "Gradus test CA"
organization = "Gradus"
serial = 1
expiration_days = 3650
ca
signing_key
cert_signing_key
EOF
    cat > "$DIR/srv.tmpl" <<EOF
cn = "10.0.2.2"
organization = "Gradus"
expiration_days = 3650
signing_key
encryption_key
ip_address = "10.0.2.2"
ip_address = "127.0.0.1"
dns_name = "localhost"
tls_www_server
EOF
    guix shell -q gnutls -- \
      certtool --generate-privkey --outfile "$DIR/ca.key" 2>/dev/null
    guix shell -q gnutls -- \
      certtool --generate-self-signed --load-privkey "$DIR/ca.key" \
      --template "$DIR/ca.tmpl" --outfile "$DIR/ca.pem" 2>/dev/null
    guix shell -q gnutls -- \
      certtool --generate-privkey --outfile "$DIR/srv.key" 2>/dev/null
    guix shell -q gnutls -- \
      certtool --generate-certificate --load-privkey "$DIR/srv.key" \
      --load-ca-certificate "$DIR/ca.pem" --load-ca-privkey "$DIR/ca.key" \
      --template "$DIR/srv.tmpl" --outfile "$DIR/srv.pem" 2>/dev/null

    # The builder key is generated here, not in /etc/guix: the host already has
    # one, and `guix archive --generate-key` refuses to write a second.  Guix's
    # own key format is what matters, and `guix publish` takes it explicitly.
    guix shell -q guix guile -- \
      guile --no-auto-compile "$ROOT/scripts/rig/make-cache-key.scm" "$DIR" \
      >/dev/null 2>&1
    KEY="$DIR/cache-key"
    cp "$KEY.pub" "$DIR/cache.pub"

    mkdir -p "$DIR/cache"
    # 9>&- : the cell holds the matrix lock on fd 9, and a daemon that inherits
    # it keeps the lock alive after the cell ends -- the next cell then finds
    # it held and skips itself.
    setsid guix publish --port="$BEHIND" --listen=127.0.0.1 \
      --cache="$DIR/cache" --private-key="$KEY.sec" --public-key="$KEY.pub" \
      >"$DIR/publish.log" 2>&1 9>&- &
    echo $! > "$DIR/publish.pid"

    setsid guix shell -q socat -- \
      socat -v "OPENSSL-LISTEN:$PORT,bind=0.0.0.0,reuseaddr,fork,verify=0,cert=$DIR/srv.pem,key=$DIR/srv.key" \
      TCP:127.0.0.1:"$BEHIND" >"$DIR/socat.log" 2>&1 9>&- &
    echo $! > "$DIR/socat.pid"

    # `--cacert' does not win over the CA bundle the environment names: a
    # shell that exports CURL_CA_BUNDLE (or SSL_CERT_FILE / SSL_CERT_DIR)
    # makes curl verify the test CA against the system bundle instead, and
    # the probe fails on a server that is up and serving.  Clear all three
    # for the probe so the certificate this script made is the one trusted.
    probe() {
      env -u CURL_CA_BUNDLE -u SSL_CERT_FILE -u SSL_CERT_DIR \
        curl -s --max-time "$1" --cacert "$DIR/ca.pem" \
          "https://127.0.0.1:$PORT/nix-cache-info" >/dev/null 2>&1
    }

    i=0
    while [ $i -lt 40 ]; do
      probe 3 && break
      i=$((i + 1)); sleep 2
    done
    probe 5 \
      || { echo "the substitute server did not answer on $PORT" >&2; exit 1; }
    echo "substitute server up on $PORT (CA $DIR/ca.pem)"
    ;;
  stop)
    [ -f "$DIR/socat.pid" ] && kill "$(cat "$DIR/socat.pid")" 2>/dev/null || true
    [ -f "$DIR/publish.pid" ] && kill "$(cat "$DIR/publish.pid")" 2>/dev/null || true
    pkill -f "guix publish --port=$BEHIND" 2>/dev/null || true
    pkill -f "OPENSSL-LISTEN:$PORT" 2>/dev/null || true
    echo "substitute server stopped"
    ;;
  *) echo "unknown action: $ACTION" >&2; exit 2 ;;
esac
