# lib/netns.nix
{
  helpers = ''
    set -euo pipefail

    LAB_RUN="/tmp/netlab"
    mkdir -p "$LAB_RUN"

    require_root() {
      if [ "$(id -u)" -ne 0 ]; then
        echo "[ERROR] ip netns 작업을 위해 root 권한이 필요합니다. (sudo 사용)" >&2
        exit 1
      fi
    }

    cleanup_all() {
      require_root
      echo "[*] 기존 netlab 프로세스 및 네임스페이스 정리 중..."
      if [ -d "$LAB_RUN" ]; then
        find "$LAB_RUN" -name "*.pid" -exec sh -c 'kill "$(cat "$1")" 2>/dev/null || true' _ {} \;
      fi
      for ns in $(ip -o netns list 2>/dev/null | awk '{print $1}'); do
        ip netns pids "$ns" 2>/dev/null | xargs -r kill -9 2>/dev/null || true
        ip netns del "$ns" 2>/dev/null || true
      done
      rm -rf "$LAB_RUN" /var/run/frr/rt* 2>/dev/null || true
      mkdir -p "$LAB_RUN"
    }

    mk_ns() {
      local ns="$1"
      ip netns add "$ns"
      ip netns exec "$ns" ip link set lo up
    }

    # link_ns <ns1> <if1> <ns2> <if2>
    link_ns() {
      local ns1="$1" if1="$2" ns2="$3" if2="$4"
      ip link add "$if1" type veth peer name "$if2"
      ip link set "$if1" netns "$ns1"
      ip link set "$if2" netns "$ns2"
      ip netns exec "$ns1" ip link set "$if1" up
      ip netns exec "$ns2" ip link set "$if2" up
    }

    set_ip() {
      local ns="$1" iface="$2" cidr="$3"
      ip netns exec "$ns" ip addr add "$cidr" dev "$iface"
    }

    enable_forward() {
      local ns="$1"
      ip netns exec "$ns" sysctl -qw net.ipv4.ip_forward=1
    }

    # mk_bridge <sw_ns> <br_name> <port1> [port2 ...]
    mk_bridge() {
      local ns="$1" br="$2"; shift 2
      ip netns exec "$ns" ip link add "$br" type bridge
      ip netns exec "$ns" ip link set "$br" up
      for port in "$@"; do
        ip netns exec "$ns" ip link set "$port" master "$br"
        ip netns exec "$ns" ip link set "$port" up
      done
    }
  '';
}
