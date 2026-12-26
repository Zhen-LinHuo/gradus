#!/bin/sh
# Start a logging HTTP proxy for one cell, and stop it afterwards.
#
#   proxy-up.sh start DIR   -> writes DIR/proxy.pid, logs to DIR/proxy.log
#   proxy-up.sh stop  DIR
#
# The guest reaches the host as 10.0.2.2 under QEMU's user networking, so that
# is the only client the proxy allows besides loopback.  The log is the
# evidence: a cell that installed "through the proxy" without a single request
# in this file installed through something else.
set -eu
ACTION=${1:?usage: proxy-up.sh start|stop DIR}
DIR=${2:?usage: proxy-up.sh start|stop DIR}
mkdir -p "$DIR"

case $ACTION in
  start)
    rm -f "$DIR/proxy.log" "$DIR/proxy.pid"
    cat > "$DIR/tinyproxy.conf" <<EOF
Port 3128
Listen 0.0.0.0
Timeout 900
LogFile "$DIR/proxy.log"
LogLevel Connect
Allow 10.0.2.0/24
Allow 127.0.0.1
EOF
    setsid guix shell -q tinyproxy -- \
      tinyproxy -d -c "$DIR/tinyproxy.conf" >"$DIR/proxy.out" 2>&1 9>&- &
    echo $! > "$DIR/proxy.pid"
    # Wait for the port rather than sleeping blindly.
    i=0
    while [ $i -lt 30 ]; do
      if (exec 3<>/dev/tcp/127.0.0.1/3128) 2>/dev/null; then exec 3>&-; break; fi
      i=$((i + 1)); sleep 1
    done
    echo "proxy up on 3128 ($DIR)"
    ;;
  stop)
    [ -f "$DIR/proxy.pid" ] && kill "$(cat "$DIR/proxy.pid")" 2>/dev/null || true
    pkill -f "tinyproxy -d -c $DIR" 2>/dev/null || true
    echo "proxy stopped"
    ;;
  *) echo "unknown action: $ACTION" >&2; exit 2 ;;
esac
