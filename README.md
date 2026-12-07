# network-lab

> 실무·실습 표준인 **WSL2 `systemd=true` 설정**과 계층적으로 난이도가 올라가는 5단계 네트워크 실습 커리큘럼(L2 브리지 → L3/NAT → OSPF 동적 라우팅 → DNS/LB/웹 서비스 → 통합 엔터프라이즈 망)을 기준으로 전체 절차와 실행 가능한 Nix Flake 코드를 구성했습니다.

---

## 1. Windows WSL2 + Ubuntu 24.04 설치 및 Nix Flake 환경 구성

### 1단계: WSL2 및 Ubuntu 24.04 설치 (Windows PowerShell 관리자 권한)

```powershell
wsl --install -d Ubuntu-24.04
```

설치가 끝나고 재부팅이 필요하면 재부팅한 뒤, Ubuntu 24.04 첫 실행 창에서 초기 일반 계정(예: `labuser`)과 비밀번호를 생성합니다.

### 2단계: `/etc/wsl.conf` 설정 및 WSL 재시작

Nix 다중 사용자 데몬(`nix-daemon`)과 네트워크 격리 실습을 안정적으로 구동하려면 `systemd=true`가 필요합니다. Ubuntu 24.04 터미널에서 `/etc/wsl.conf`를 작성합니다.

```bash
sudo tee /etc/wsl.conf > /dev/null <<'EOF'
[boot]
systemd=true

[network]
hostname=UBUNTU
generateResolvConf=false

# 매번 sudo 없이 ip netns를 실행하려면 아래 주석을 해제할 수 있으나,
# 공식 Nix 설치 스크립트는 root 실행을 거부하므로 Nix 설치 완료 후 켜는 것을 권장합니다.
# [user]
# default=root
EOF
```

* **`generateResolvConf=false` 주의사항:** 자동 DNS 생성을 끄면 재시작 후 외부 도메인 해석이 끊겨 Nix 다운로드가 실패할 수 있으므로, 재시작 전 `/etc/resolv.conf`를 수동으로 고정해 둡니다.

```bash
sudo rm -f /etc/resolv.conf
echo -e "nameserver 8.8.8.8\nnameserver 1.1.1.1" | sudo tee /etc/resolv.conf
```

설정을 반영하기 위해 **Windows PowerShell**에서 WSL을 완전히 종료한 뒤 다시 실행합니다.

```powershell
wsl --shutdown
wsl -d Ubuntu-24.04
```

재접속 후 `systemd`와 인터넷 연결을 확인합니다.

```bash
systemctl is-system-running   # running 또는 degraded 출력 시 정상
ping -c 2 nixos.org
```

### 3단계: Nix 설치 및 Flake 활성화

공식 Nix 멀티유저 설치 스크립트는 보안상 `root` 권한으로 직접 실행하는 것을 차단하므로, **일반 사용자 계정(`sudo` 가능)** 상태에서 실행합니다.

```bash
sudo apt update && sudo apt install -y curl git xz-utils
sh <(curl -L https://nixos.org/nix/install) --daemon
```

*(이미 `default=root`로 로그인한 상태라면 일반 계정으로 `su - labuser` 전환 후 위 명령을 실행하거나, root 환경과 Flake 자동 활성화를 지원하는 Determinate 설치기 `curl --proto '=https' --tlsv1.2 -sSf -L [https://install.determinate.systems/nix](https://install.determinate.systems/nix) | sh -s -- install`를 사용합니다.)*

설치 완료 후 셸에 Nix 경로를 로드하고 Flake 기능을 활성화합니다.

```bash
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh

sudo mkdir -p /etc/nix
echo "experimental-features = nix-command flakes" | sudo tee -a /etc/nix/nix.conf
sudo systemctl restart nix-daemon

nix flake --version
```

---

## 2. 계층적(Layered) Nix Flake 프로젝트 아키텍처

Docker나 별도 에뮬레이터 없이 `ip netns`만 사용할 때 가장 큰 문제는 미션마다 패키지와 스크립트가 중복되는 것입니다. 이를 해결하기 위해 패키지 레이어(Layer 1 → 4)와 공통 netns 헬퍼 라이브러리(`lib/netns.nix`)를 분리하고, 각 미션이 이전 레이어를 상속(`++`)하도록 설계합니다.

### 계층 구조 설계표

| 계층 / 미션 | 상속 관계 | 추가되는 Nix 패키지 | 핵심 네트워크 주제 |
| --- | --- | --- | --- |
| **Layer 1 (`m1`)** | Base | `iproute2`, `iputils`, `tcpdump`, `ethtool` | L2 브리지(스위치), veth, ARP/ICMP |
| **Layer 2 (`m2`)** | Layer 1 + FW | `iptables`, `conntrack-tools`, `traceroute` | L3 정적 라우팅, `ip_forward`, SNAT/방화벽 |
| **Layer 3 (`m3`)** | Layer 2 + Routing | `frr` (`zebra`, `ospfd`, `vtysh`) | FRR 기반 OSPF 동적 라우팅 및 장애 절체 |
| **Layer 4 (`m4`)** | Layer 3 + Service | `dnsmasq`, `bind.dnsutils`(`dig`), `haproxy`, `python3`, `curl` | 내부 DNS, L7 로드밸런서, 다중 웹 서버 |
| **Mission 5 (`m5`)** | Layer 4 전체 통합 | Layer 1~4 전 패키지 재사용 | LAN + 방화벽/NAT + OSPF 백본 + DMZ 통합망 |

### 디렉터리 구조

반드시 Windows 경로(`/mnt/c/...`)가 아닌 **Linux 홈 디렉터리(`~/netlab`)** 안에서 작업해야 파일 권한 및 속도가 정상적으로 유지됩니다.

```text
~/netlab/
├── flake.nix              # 최상위 진입점 (devShells.m1~m5, apps.m1-up~m5-up, apps.clean)
├── lib/
│   └── netns.nix          # 공통 ip netns / veth / bridge / cleanup 셸 함수 모듈
├── layers/
│   └── default.nix        # 단계별(Layer 1~4) 패키지 상속 정의
└── missions/
    ├── 01-l2-ping.nix     # 미션 1: L2 브리지 + ARP/Ping
    ├── 02-static-nat.nix  # 미션 2: L3 정적 라우팅 + iptables NAT
    ├── 03-ospf-frr.nix    # 미션 3: 3-Router OSPF 동적 라우팅
    ├── 04-dns-lb-web.nix  # 미션 4: DNS + HAProxy + Web 2대
    └── 05-enterprise.nix  # 미션 5: 13노드 통합 엔터프라이즈 토폴로지
```

### 1) 공통 헬퍼 라이브러리: `lib/netns.nix`

모든 미션 스크립트가 공유하는 네임스페이스 생성, veth 연결, 브리지 구성, 일괄 정리 함수를 정의합니다.

```nix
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
```

### 2) 계층적 패키지 정의: `layers/default.nix`

각 레이어가 하위 레이어의 패키지 리스트를 그대로 이어받아 복잡도를 누적합니다.

```nix
# layers/default.nix
{ pkgs }:
let
  # Layer 1: L2 기본 네트워킹 및 패킷 캡처
  l1 = with pkgs; [
    iproute2
    iputils
    tcpdump
    ethtool
    procps
    coreutils
    gawk
    findutils
  ];

  # Layer 2: L3 라우팅 및 방화벽/NAT 추가
  l2 = l1 ++ (with pkgs; [
    iptables
    conntrack-tools
    traceroute
  ]);

  # Layer 3: FRR 동적 라우팅 데몬 추가
  l3 = l2 ++ (with pkgs; [
    frr
  ]);

  # Layer 4: DNS, 로드밸런서, 웹 서비스 및 클라이언트 도구 추가
  l4 = l3 ++ (with pkgs; [
    dnsmasq
    bind.dnsutils
    haproxy
    python3
    curl
    netcat-gnu
  ]);

  # FRR 데몬(zebra, ospfd)이 libexec/frr에 위치하므로 PATH에 함께 포함
  mkBinPath = deps:
    (pkgs.lib.makeBinPath deps)
    + (pkgs.lib.optionalString (builtins.elem pkgs.frr deps) ":${pkgs.frr}/libexec/frr");

  mkMissionApp = { name, deps, body }:
    let
      netnsLib = import ../lib/netns.nix;
    in
    pkgs.writeShellScriptBin name ''
      export PATH="${mkBinPath deps}:$PATH"
      ${netnsLib.helpers}
      ${body}
    '';
in
{
  inherit l1 l2 l3 l4 mkBinPath mkMissionApp;
}
```

### 3) 최상위 Flake: `flake.nix`

미션별 실행 앱(`m1-up` ~ `m5-up`, `clean`)과 대화형 개발 셸(`devShells.m1` ~ `m5`)을 한곳에서 노출합니다.

```nix
# flake.nix
{
  description = "Layered Nix Flake + ip netns Network Lab (Missions 1-5)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-24.11";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      layers = import ./layers { inherit pkgs; };

      m1 = import ./missions/01-l2-ping.nix { inherit layers; };
      m2 = import ./missions/02-static-nat.nix { inherit layers; };
      m3 = import ./missions/03-ospf-frr.nix { inherit layers; };
      m4 = import ./missions/04-dns-lb-web.nix { inherit layers; };
      m5 = import ./missions/05-enterprise.nix { inherit layers; };

      clean = layers.mkMissionApp {
        name = "netlab-clean";
        deps = layers.l1;
        body = ''
          cleanup_all
          echo "[OK] 모든 netns 및 프로세스가 정리되었습니다."
        '';
      };

      asApp = drv: name: {
        type = "app";
        program = "${drv}/bin/${name}";
      };

      mkLayerShell = name: deps:
        pkgs.mkShell {
          name = "netlab-${name}";
          packages = deps;
          shellHook = ''
            export PATH="${layers.mkBinPath deps}:$PATH"
            echo "=== NetLab ${name} Shell 로드 완료 ==="
          '';
        };
    in
    {
      packages.${system} = {
        inherit m1 m2 m3 m4 m5 clean;
      };

      apps.${system} = {
        m1-up = asApp m1 "m1-up";
        m2-up = asApp m2 "m2-up";
        m3-up = asApp m3 "m3-up";
        m4-up = asApp m4 "m4-up";
        m5-up = asApp m5 "m5-up";
        clean = asApp clean "netlab-clean";
      };

      devShells.${system} = {
        m1 = mkLayerShell "M1-L2" layers.l1;
        m2 = mkLayerShell "M2-Static-NAT" layers.l2;
        m3 = mkLayerShell "M3-OSPF" layers.l3;
        m4 = mkLayerShell "M4-DNS-LB" layers.l4;
        m5 = mkLayerShell "M5-Enterprise" layers.l4;
        default = mkLayerShell "Full" layers.l4;
      };
    };
}
```

> **Nix Flake 필수 규칙:** 새 `.nix` 파일을 만들거나 수정한 뒤에는 반드시 `git init && git add -A`를 실행해야 Flake가 해당 파일을 인식합니다. 또한 `sudo` 실행 시 Nix 경로가 초기화될 수 있으므로, 일반 계정에서는 아래 패턴으로 실행하면 안전합니다.
```bash
nix build .#m1 && sudo ./result/bin/m1-up
# 또는 root 계정이라면 바로:
nix run .#m1-up
```

---

## 3. 미션 1~5 단계별 구성도, Nix 모듈 및 검증 방법

### 미션 1 (`01-l2-ping`): L2 브리지 스위치와 ARP/ICMP 캡처

* **사용 레이어:** `layers.l1`
* **노드 구성도**

| 노드 (`netns`) | 인터페이스 | IP 주소 | 연결 대상 | 역할 |
| --- | --- | --- | --- | --- |
| `h1` | `h1-eth0` | `10.0.1.11/24` | `sw1:sw1-p1` | 호스트 1 |
| `h2` | `h2-eth0` | `10.0.1.12/24` | `sw1:sw1-p2` | 호스트 2 |
| `sw1` | `br0` (`sw1-p1`, `sw1-p2`) | 없음 (L2 전용) | `h1`, `h2` | Linux Bridge 스위치 |

* **`missions/01-l2-ping.nix`**

```nix
{ layers }:
layers.mkMissionApp {
  name = "m1-up";
  deps = layers.l1;
  body = ''
    cleanup_all
    mk_ns h1; mk_ns h2; mk_ns sw1

    link_ns h1 h1-eth0 sw1 sw1-p1
    link_ns h2 h2-eth0 sw1 sw1-p2

    mk_bridge sw1 br0 sw1-p1 sw1-p2
    set_ip h1 h1-eth0 10.0.1.11/24
    set_ip h2 h2-eth0 10.0.1.12/24

    echo "[OK] Mission 1 (L2 Bridge) 준비 완료: h1(10.0.1.11) <-> sw1 <-> h2(10.0.1.12)"
  '';
}
```

* **실행 및 노드 간 테스트**

```bash
# 1) 토폴로지 기동
nix build .#m1 && sudo ./result/bin/m1-up

# 2) [터미널 A] 스위치(sw1)의 브리지 포트에서 L2 MAC 헤더(-e)와 ARP/ICMP 실시간 캡처
sudo ip netns exec sw1 tcpdump -i sw1-p1 -n -e "arp or icmp"

# 3) [터미널 B] h1 -> h2 Ping 및 ARP/FDB(MAC 학습) 테이블 확인
sudo ip netns exec h1 ping -c 4 10.0.1.12
sudo ip netns exec h1 ip neigh show
sudo ip netns exec sw1 bridge fdb show br br0
```

* **검증 포인트:** 첫 번째 Ping 직전 `ARP, Request who-has 10.0.1.12` 브로드캐스트와 `Reply`가 찍힌 뒤 ICMP Echo Request/Reply가 흐르는지, `bridge fdb show`에 `h1`/`h2` MAC 주소가 포트별로 학습되었는지 확인합니다.

---

### 미션 2 (`02-static-nat`): L3 정적 라우팅 + `iptables` NAT/방화벽

* **사용 레이어:** `layers.l2` (`l1` + `iptables`, `conntrack`, `traceroute`)
* **노드 구성도**

| 노드 (`netns`) | 인터페이스 | IP 주소 | 연결 대상 | 역할 |
| --- | --- | --- | --- | --- |
| `cl1` | `cl1-eth0` | `192.168.10.10/24` | `fw1:fw1-lan` | 사설망 클라이언트 (GW: `192.168.10.1`) |
| `fw1` | `fw1-lan` / `fw1-wan` | `192.168.10.1/24` / `203.0.113.1/24` | `cl1` / `wan1` | 라우터 + SNAT(`MASQUERADE`) + 상태기반 방화벽 |
| `wan1` | `wan1-eth0` | `203.0.113.10/24` | `fw1:fw1-wan` | 외부망 서버 (`192.168.10.0/24` 경로 없음) |

* **`missions/02-static-nat.nix`**

```nix
{ layers }:
layers.mkMissionApp {
  name = "m2-up";
  deps = layers.l2;
  body = ''
    cleanup_all
    mk_ns cl1; mk_ns fw1; mk_ns wan1

    link_ns cl1 cl1-eth0 fw1 fw1-lan
    link_ns fw1 fw1-wan wan1 wan1-eth0

    set_ip cl1 cl1-eth0 192.168.10.10/24
    set_ip fw1 fw1-lan  192.168.10.1/24
    set_ip fw1 fw1-wan  203.0.113.1/24
    set_ip wan1 wan1-eth0 203.0.113.10/24

    ip netns exec cl1 ip route add default via 192.168.10.1
    enable_forward fw1

    # 상태 기반 방화벽: 내부 -> 외부 허용, 외부 -> 내부 신규 차단
    ip netns exec fw1 iptables -P FORWARD DROP
    ip netns exec fw1 iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    ip netns exec fw1 iptables -A FORWARD -i fw1-lan -o fw1-wan -j ACCEPT

    # 사설 IP를 외부 인터페이스 IP(203.0.113.1)로 변환 (SNAT/MASQUERADE)
    ip netns exec fw1 iptables -t nat -A POSTROUTING -s 192.168.10.0/24 -o fw1-wan -j MASQUERADE

    echo "[OK] Mission 2 (Static Routing + NAT/FW) 준비 완료"
  '';
}
```

* **실행 및 노드 간 테스트**

```bash
nix build .#m2 && sudo ./result/bin/m2-up

# [터미널 A] 외부 노드(wan1)에서 들어오는 패킷의 출발지 IP 확인
sudo ip netns exec wan1 tcpdump -i wan1-eth0 -n icmp

# [터미널 B] 내부(cl1) -> 외부(wan1) 통신(성공해야 함)
sudo ip netns exec cl1 ping -c 3 203.0.113.10

# 외부(wan1) -> 내부(cl1) 직접 접근(경로 부재 및 DROP으로 차단되어야 함)
sudo ip netns exec wan1 ping -c 2 -W 1 192.168.10.10 || echo "차단 확인 완료"

# NAT 변환 패킷 카운터 및 conntrack 상태 확인
sudo ip netns exec fw1 iptables -t nat -L POSTROUTING -n -v
sudo ip netns exec fw1 conntrack -L
```

* **검증 포인트:** `wan1`의 `tcpdump` 화면에서 `cl1`의 사설 IP(`192.168.10.10`)가 아닌 `203.0.113.1 > 203.0.113.10`로 소스 주소가 변환되어 수신되는지 확인합니다. *(참고: WSL2 커널 환경에 따라 `iptables` 오류가 나면 스크립트 내 `iptables`를 `iptables-legacy`로 교체합니다.)*

---

### 미션 3 (`03-ospf-frr`): FRR OSPF 동적 라우팅과 링크 장애 절체

* **사용 레이어:** `layers.l3` (`l2` + `frr`)
* **핵심 기술:** FRR의 `-N <pathspace>` 옵션을 각 라우터 이름(`rt1`, `rt2`, `rt3`)으로 지정하면 소켓(`/var/run/frr/<ns>/`)이 충돌하지 않고 독립 실행되며, `vtysh -N <ns>`로 각 라우터 CLI에 바로 접속할 수 있습니다.
* **노드 구성도 (삼각형 이중화 백본)**

| 노드 (`netns`) | 인터페이스 및 IP | 연결 대상 | 역할 |
| --- | --- | --- | --- |
| `cl1` | `cl1-eth0`: `10.10.1.10/24` | `rt1:rt1-lan` | 클라이언트 (GW: `10.10.1.1`) |
| `rt1` | `rt1-lan`: `10.10.1.1/24`, `rt1-r2`: `172.16.12.1/30`, `rt1-r3`: `172.16.13.1/30` | `cl1`, `rt2`, `rt3` | OSPF Area 0 (Router-ID `1.1.1.1`) |
| `rt2` | `rt2-r1`: `172.16.12.2/30`, `rt2-r3`: `172.16.23.1/30` | `rt1`, `rt3` | OSPF Area 0 (Router-ID `2.2.2.2`) |
| `rt3` | `rt3-r2`: `172.16.23.2/30`, `rt3-r1`: `172.16.13.2/30`, `rt3-lan`: `10.10.3.1/24` | `rt2`, `rt1`, `sv1` | OSPF Area 0 (Router-ID `3.3.3.3`) |
| `sv1` | `sv1-eth0`: `10.10.3.10/24` | `rt3:rt3-lan` | 서버 (GW: `10.10.3.1`) |

* **`missions/03-ospf-frr.nix`**

```nix
{ layers }:
layers.mkMissionApp {
  name = "m3-up";
  deps = layers.l3;
  body = ''
    cleanup_all
    for n in cl1 rt1 rt2 rt3 sv1; do mk_ns "$n"; done

    link_ns cl1 cl1-eth0 rt1 rt1-lan
    link_ns rt1 rt1-r2   rt2 rt2-r1
    link_ns rt2 rt2-r3   rt3 rt3-r2
    link_ns rt1 rt1-r3   rt3 rt3-r1
    link_ns rt3 rt3-lan  sv1 sv1-eth0

    set_ip cl1 cl1-eth0 10.10.1.10/24
    set_ip rt1 rt1-lan  10.10.1.1/24
    set_ip rt1 rt1-r2   172.16.12.1/30
    set_ip rt1 rt1-r3   172.16.13.1/30
    set_ip rt2 rt2-r1   172.16.12.2/30
    set_ip rt2 rt2-r3   172.16.23.1/30
    set_ip rt3 rt3-r2   172.16.23.2/30
    set_ip rt3 rt3-r1   172.16.13.2/30
    set_ip rt3 rt3-lan  10.10.3.1/24
    set_ip sv1 sv1-eth0 10.10.3.10/24

    ip netns exec cl1 ip route add default via 10.10.1.1
    ip netns exec sv1 ip route add default via 10.10.3.1

    start_ospf_router() {
      local rt="$1" rid="$2" cost_direct="$3"
      enable_forward "$rt"
      mkdir -p "/var/run/frr/$rt" "$LAB_RUN/$rt"

      cat > "$LAB_RUN/$rt/zebra.conf" <<EOF
hostname $rt
EOF
      cat > "$LAB_RUN/$rt/ospfd.conf" <<EOF
hostname $rt
router ospf
 ospf router-id $rid
 network 10.10.0.0/16 area 0
 network 172.16.0.0/16 area 0
EOF
      # rt1 <-> rt3 직결 링크에 높은 Cost를 주어 평소에는 rt1->rt2->rt3 경유 유도
      if [ "$rt" = "rt1" ] && [ -n "$cost_direct" ]; then
        cat >> "$LAB_RUN/$rt/ospfd.conf" <<EOF
interface rt1-r3
 ip ospf cost $cost_direct
EOF
      fi
      if [ "$rt" = "rt3" ] && [ -n "$cost_direct" ]; then
        cat >> "$LAB_RUN/$rt/ospfd.conf" <<EOF
interface rt3-r1
 ip ospf cost $cost_direct
EOF
      fi

      ip netns exec "$rt" zebra -d -N "$rt" -u root -g root -f "$LAB_RUN/$rt/zebra.conf" -i "$LAB_RUN/$rt/zebra.pid"
      sleep 0.3
      ip netns exec "$rt" ospfd -d -N "$rt" -u root -g root -f "$LAB_RUN/$rt/ospfd.conf" -i "$LAB_RUN/$rt/ospfd.pid"
    }

    start_ospf_router rt1 1.1.1.1 100
    start_ospf_router rt2 2.2.2.2 ""
    start_ospf_router rt3 3.3.3.3 100

    echo "[OK] Mission 3 (FRR OSPF) 기동 완료. OSPF 수렴까지 약 5~10초 대기하세요."
  '';
}
```

* **실행 및 노드 간 테스트 (OSPF 수렴 + 장애 절체 실험)**

```bash
nix build .#m3 && sudo ./result/bin/m3-up

# 1) OSPF 인접(Neighbor) 및 학습된 동적 라우팅 테이블 확인
sudo ip netns exec rt1 vtysh -N rt1 -c "show ip ospf neighbor"
sudo ip netns exec rt1 ip route show proto ospf

# 2) [터미널 A] 멀티캐스트(224.0.0.5) OSPF Hello/LSA 패킷 캡처
sudo ip netns exec rt1 tcpdump -i rt1-r2 -n proto ospf

# 3) [터미널 B] 경로 추적 (초기: rt1 -> rt2 -> rt3 경유) 및 Ping 테스트
sudo ip netns exec cl1 traceroute -n 10.10.3.10
sudo ip netns exec cl1 ping -c 4 10.10.3.10

# 4) 장애 절체(Failover) 테스트: 주 경로(rt1-r2) 강제 단절 후 우회 경로(rt1->rt3) 자동 복구 확인
sudo ip netns exec rt1 ip link set rt1-r2 down
sleep 15   # Dead Interval 경과 후 재수렴
sudo ip netns exec cl1 traceroute -n 10.10.3.10
```

---

### 미션 4 (`04-dns-lb-web`): DNS + HAProxy 로드밸런서 + 다중 웹 서버

* **사용 레이어:** `layers.l4` (`l3` + `dnsmasq`, `dig`, `haproxy`, `python3`, `curl`)
* **노드 구성도**

| 노드 (`netns`) | 인터페이스 및 IP | 연결 대상 | 실행 데몬 및 역할 |
| --- | --- | --- | --- |
| `sw1` | `br0` (5포트) | 전체 노드 | L2 브리지 (`10.20.0.0/24`) |
| `cl1` | `cl1-eth0`: `10.20.0.10/24` | `sw1` | 클라이언트 (`dig`, `curl`) |
| `ns1` | `ns1-eth0`: `10.20.0.53/24` | `sw1` | `dnsmasq` (`app.lab.local` → `10.20.0.100`) |
| `lb1` | `lb1-eth0`: `10.20.0.100/24` | `sw1` | `haproxy` (HTTP 80 Round-Robin → `sv1`, `sv2`) |
| `sv1` | `sv1-eth0`: `10.20.0.101/24` | `sw1` | Python HTTP 서버 (`Hello from SV1`) |
| `sv2` | `sv2-eth0`: `10.20.0.102/24` | `sw1` | Python HTTP 서버 (`Hello from SV2`) |

* **`missions/04-dns-lb-web.nix`**

```nix
{ layers }:
layers.mkMissionApp {
  name = "m4-up";
  deps = layers.l4;
  body = ''
    cleanup_all
    for n in sw1 cl1 ns1 lb1 sv1 sv2; do mk_ns "$n"; done

    for n in cl1 ns1 lb1 sv1 sv2; do
      link_ns "$n" "''${n}-eth0" sw1 "sw1-''${n}"
    done
    mk_bridge sw1 br0 sw1-cl1 sw1-ns1 sw1-lb1 sw1-sv1 sw1-sv2

    set_ip cl1 cl1-eth0 10.20.0.10/24
    set_ip ns1 ns1-eth0 10.20.0.53/24
    set_ip lb1 lb1-eth0 10.20.0.100/24
    set_ip sv1 sv1-eth0 10.20.0.101/24
    set_ip sv2 sv2-eth0 10.20.0.102/24

    # 1) DNS 서버 (ns1)
    ip netns exec ns1 dnsmasq \
      --interface=ns1-eth0 --bind-interfaces --no-resolv \
      --address=/app.lab.local/10.20.0.100 \
      --pid-file="$LAB_RUN/ns1.pid"

    # 2) 백엔드 웹 서버 2대 (sv1, sv2)
    for sv in sv1 sv2; do
      mkdir -p "$LAB_RUN/www-$sv"
      echo "Hello from $sv ($(date +%H:%M:%S))" > "$LAB_RUN/www-$sv/index.html"
      ip netns exec "$sv" python3 -m http.server 8080 --directory "$LAB_RUN/www-$sv" \
        > "$LAB_RUN/$sv.log" 2>&1 &
      echo $! > "$LAB_RUN/$sv.pid"
    done

    # 3) HAProxy 로드밸런서 (lb1)
    cat > "$LAB_RUN/haproxy.cfg" <<'EOF'
global
    maxconn 256
defaults
    mode http
    timeout connect 5s
    timeout client  10s
    timeout server  10s
frontend web_front
    bind *:80
    default_backend web_back
backend web_back
    balance roundrobin
    server sv1 10.20.0.101:8080 check
    server sv2 10.20.0.102:8080 check
EOF
    ip netns exec lb1 haproxy -f "$LAB_RUN/haproxy.cfg" -D -p "$LAB_RUN/lb1.pid"

    echo "[OK] Mission 4 (DNS + HAProxy LB + Web) 준비 완료"
  '';
}
```

* **실행 및 노드 간 테스트**

```bash
nix build .#m4 && sudo ./result/bin/m4-up

# 1) DNS 질의 검증 (ns1 -> app.lab.local)
sudo ip netns exec cl1 dig +short @10.20.0.53 app.lab.local

# 2) [터미널 A] DNS(53) 및 HTTP(80/8080) 트래픽 동시 캡처
sudo ip netns exec lb1 tcpdump -i lb1-eth0 -n "port 80 or port 8080"

# 3) [터미널 B] 도메인 해석 결과를 이용해 로드밸런싱(sv1 <-> sv2 교대 응답) 확인
for i in 1 2 3 4; do
  IP=$(sudo ip netns exec cl1 dig +short @10.20.0.53 app.lab.local)
  sudo ip netns exec cl1 curl -s --resolve "app.lab.local:80:$IP" http://app.lab.local
done
```

* **검증 포인트:** `curl` 반복 호출 시 `Hello from sv1`, `Hello from sv2`가 번갈아 출력되고, `lb1`의 `tcpdump`에서 `10.20.0.10 -> 10.20.0.100:80` 요청이 `10.20.0.100 -> 10.20.0.101:8080` 및 `10.20.0.102:8080`으로 프록시되는 흐름을 확인합니다.

---

### 미션 5 (`05-enterprise`): 13노드 통합 엔터프라이즈 네트워크

미션 1~4의 모든 구성 요소(L2 브리지 + NAT/방화벽 + 3-Router OSPF 백본 + DMZ DNS/LB/Web)를 단일 토폴로지로 통합합니다.

* **사용 레이어:** `layers.l4` (전체 계층 재사용)
* **노드 구성도 (13노드)**

| 존(Zone) | 노드 (`netns`) | IP 대역 / 주소 | 연결 경로 | 역할 |
| --- | --- | --- | --- | --- |
| **사내 LAN** | `cl1`, `cl2`, `sw1` | `192.168.10.11~12/24` | `cl1,cl2` → `sw1` → `fw1` | 사내 PC + 액세스 스위치 |
| **경계 보안** | `fw1` | LAN `192.168.10.1/24` / Core `172.16.0.1/30` | `sw1` ↔ `rt1` | NAT(`MASQUERADE`) + 상태 방화벽 |
| **OSPF 백본** | `rt1`, `rt2`, `rt3` | `172.16.12.0/30`, `172.16.23.0/30`, `172.16.13.0/30` | 삼각형 풀메시 + `rt1`↔`fw1`, `rt3`↔`sw2`, `rt2`↔`ext1` | FRR OSPF Area 0 코어 라우터 |
| **외부망** | `ext1` | `203.0.113.10/24` (GW `203.0.113.1`) | `rt2:rt2-ext` | 외부 사용자 시뮬레이션 |
| **DMZ 서비스** | `sw2`, `ns1`, `lb1`, `sv1`, `sv2` | `10.20.0.0/24` (GW `10.20.0.1`=`rt3`) | `rt3` → `sw2` → `ns1(.53)`, `lb1(.100)`, `sv1(.101)`, `sv2(.102)` | DMZ 스위치 + DNS + HAProxy + 웹팜 |

* **`missions/05-enterprise.nix` (핵심 조합 구조)**

```nix
{ layers }:
layers.mkMissionApp {
  name = "m5-up";
  deps = layers.l4;
  body = ''
    cleanup_all
    for n in cl1 cl2 sw1 fw1 rt1 rt2 rt3 ext1 sw2 ns1 lb1 sv1 sv2; do mk_ns "$n"; done

    # 1) 사내 LAN (Layer 1 패턴 재사용)
    link_ns cl1 cl1-eth0 sw1 sw1-cl1
    link_ns cl2 cl2-eth0 sw1 sw1-cl2
    link_ns fw1 fw1-lan  sw1 sw1-fw1
    mk_bridge sw1 br0 sw1-cl1 sw1-cl2 sw1-fw1
    set_ip cl1 cl1-eth0 192.168.10.11/24
    set_ip cl2 cl2-eth0 192.168.10.12/24
    set_ip fw1 fw1-lan  192.168.10.1/24
    ip netns exec cl1 ip route add default via 192.168.10.1
    ip netns exec cl2 ip route add default via 192.168.10.1

    # 2) 방화벽/NAT -> Core 연결 (Layer 2 패턴 재사용)
    link_ns fw1 fw1-core rt1 rt1-fw1
    set_ip fw1 fw1-core 172.16.0.1/30
    set_ip rt1 rt1-fw1  172.16.0.2/30
    ip netns exec fw1 ip route add default via 172.16.0.2
    enable_forward fw1
    ip netns exec fw1 iptables -P FORWARD DROP
    ip netns exec fw1 iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    ip netns exec fw1 iptables -A FORWARD -i fw1-lan -o fw1-core -j ACCEPT
    ip netns exec fw1 iptables -t nat -A POSTROUTING -s 192.168.10.0/24 -o fw1-core -j MASQUERADE

    # 3) OSPF 백본 + 외부망 + DMZ 게이트웨이 (Layer 3 패턴 재사용)
    link_ns rt1 rt1-r2 rt2 rt2-r1
    link_ns rt2 rt2-r3 rt3 rt3-r2
    link_ns rt1 rt1-r3 rt3 rt3-r1
    link_ns rt2 rt2-ext ext1 ext1-eth0
    link_ns rt3 rt3-dmz sw2 sw2-rt3

    set_ip rt1 rt1-r2 172.16.12.1/30; set_ip rt2 rt2-r1 172.16.12.2/30
    set_ip rt2 rt2-r3 172.16.23.1/30; set_ip rt3 rt3-r2 172.16.23.2/30
    set_ip rt1 rt1-r3 172.16.13.1/30; set_ip rt3 rt3-r1 172.16.13.2/30
    set_ip rt2 rt2-ext 203.0.113.1/24; set_ip ext1 ext1-eth0 203.0.113.10/24
    set_ip rt3 rt3-dmz 10.20.0.1/24
    ip netns exec ext1 ip route add default via 203.0.113.1

    for pair in "rt1:1.1.1.1" "rt2:2.2.2.2" "rt3:3.3.3.3"; do
      rt="''${pair%%:*}"; rid="''${pair##*:}"
      enable_forward "$rt"
      mkdir -p "/var/run/frr/$rt" "$LAB_RUN/$rt"
      echo "hostname $rt" > "$LAB_RUN/$rt/zebra.conf"
      cat > "$LAB_RUN/$rt/ospfd.conf" <<EOF
hostname $rt
router ospf
 ospf router-id $rid
 network 172.16.0.0/16 area 0
 network 10.20.0.0/24 area 0
 network 203.0.113.0/24 area 0
EOF
      ip netns exec "$rt" zebra -d -N "$rt" -u root -g root -f "$LAB_RUN/$rt/zebra.conf" -i "$LAB_RUN/$rt/zebra.pid"
      sleep 0.2
      ip netns exec "$rt" ospfd -d -N "$rt" -u root -g root -f "$LAB_RUN/$rt/ospfd.conf" -i "$LAB_RUN/$rt/ospfd.pid"
    done

    # 4) DMZ 서비스 존 (Layer 4 패턴 재사용)
    for n in ns1 lb1 sv1 sv2; do link_ns "$n" "''${n}-eth0" sw2 "sw2-''${n}"; done
    mk_bridge sw2 br0 sw2-rt3 sw2-ns1 sw2-lb1 sw2-sv1 sw2-sv2
    set_ip ns1 ns1-eth0 10.20.0.53/24
    set_ip lb1 lb1-eth0 10.20.0.100/24
    set_ip sv1 sv1-eth0 10.20.0.101/24
    set_ip sv2 sv2-eth0 10.20.0.102/24
    for n in ns1 lb1 sv1 sv2; do ip netns exec "$n" ip route add default via 10.20.0.1; done

    ip netns exec ns1 dnsmasq --interface=ns1-eth0 --bind-interfaces --no-resolv \
      --address=/app.corp.local/10.20.0.100 --pid-file="$LAB_RUN/ns1.pid"

    for sv in sv1 sv2; do
      mkdir -p "$LAB_RUN/www-$sv"
      echo "Enterprise Response from $sv" > "$LAB_RUN/www-$sv/index.html"
      ip netns exec "$sv" python3 -m http.server 8080 --directory "$LAB_RUN/www-$sv" \
        > "$LAB_RUN/$sv.log" 2>&1 &
      echo $! > "$LAB_RUN/$sv.pid"
    done

    cat > "$LAB_RUN/haproxy.cfg" <<'EOF'
global
    maxconn 256
defaults
    mode http
    timeout connect 5s
    timeout client  10s
    timeout server  10s
frontend web_front
    bind *:80
    default_backend web_back
backend web_back
    balance roundrobin
    server sv1 10.20.0.101:8080 check
    server sv2 10.20.0.102:8080 check
EOF
    ip netns exec lb1 haproxy -f "$LAB_RUN/haproxy.cfg" -D -p "$LAB_RUN/lb1.pid"

    echo "[OK] Mission 5 (13-Node Enterprise Full) 기동 완료. OSPF 수렴까지 약 10초 대기하세요."
  '';
}
```

* **실행 및 End-to-End 통합 테스트**

```bash
nix build .#m5 && sudo ./result/bin/m5-up
sleep 10

# 1) End-to-End 경로 확인: 사내 PC(cl1) -> fw1(NAT) -> rt1 -> rt3(OSPF) -> lb1(DMZ)
sudo ip netns exec cl1 traceroute -n 10.20.0.100

# 2) End-to-End 서비스 호출: 사내 PC(cl1)에서 DMZ DNS(10.20.0.53) 조회 후 웹 서비스 호출
IP=$(sudo ip netns exec cl1 dig +short @10.20.0.53 app.corp.local)
sudo ip netns exec cl1 curl -s --resolve "app.corp.local:80:$IP" http://app.corp.local
sudo ip netns exec cl1 curl -s --resolve "app.corp.local:80:$IP" http://app.corp.local

# 3) 외부 사용자(ext1) -> DMZ 웹 접속(허용) vs 사내 PC(192.168.10.11) 접속(방화벽/NAT 차단)
sudo ip netns exec ext1 curl -s http://10.20.0.100
sudo ip netns exec ext1 ping -c 2 -W 1 192.168.10.11 || echo "사내망 침투 차단 확인"

# 4) 다중 지점 패킷 추적 (Windows Terminal 분할 창으로 동시 실행 추천)
# 창 1 (NAT 변환 전): sudo ip netns exec fw1 tcpdump -i fw1-lan  -n "host 10.20.0.100"
# 창 2 (NAT 변환 후): sudo ip netns exec fw1 tcpdump -i fw1-core -n "host 10.20.0.100"
# 창 3 (DMZ 백엔드):  sudo ip netns exec lb1 tcpdump -i lb1-eth0 -n "port 80 or port 8080"
```

---

## 4. 노드 간 테스트·디버깅 치트시트

실습 중 `nix develop .#m5` 셸에 진입해 두면 `tcpdump`, `vtysh`, `dig`, `curl` 등이 모두 `PATH`에 잡혀 있어 바로 진단할 수 있습니다.

| 목적 | 실행 명령어 |
| --- | --- |
| 현재 생성된 모든 노드 확인 | `ip netns list` |
| 특정 노드 내부 셸로 진입 | `sudo ip netns exec rt1 bash` |
| 특정 노드 IP / 라우팅 테이블 조회 | `sudo ip netns exec cl1 ip -br addr && sudo ip netns exec cl1 ip route` |
| 특정 목적지로 나가는 경로 시뮬레이션 | `sudo ip netns exec rt1 ip route get 10.20.0.100` |
| 실시간 패킷 덤프 (pcap 저장 포함) | `sudo ip netns exec fw1 tcpdump -i any -n -w /tmp/capture.pcap` |
| 특정 노드에서 열린 포트 확인 | `sudo ip netns exec lb1 ss -tulpn` |
| 실습 종료 및 모든 리소스 초기화 | `nix build .#clean && sudo ./result/bin/netlab-clean` |

---

**Nix 설정**은 중복 선언이나 수동 정리(cleanup) 없이 **계층적(모듈형)으로 상속·합성**할 수 있습니다. 반면 Linux 네트워크 네임스페이스(`netns`)는 계층 구조가 아닌 **완전히 독립된 평면(Flat) 구조**로 생성됩니다.

---

### 1. Nix Flake의 계층적 환경 구성 (중복·Cleanup 불필요)

`apt`처럼 호스트 OS의 전역 상태를 직접 바꾸는 방식은 미션 3에서 설치한 `frr` 패키지가 미션 1에 남지 않도록 삭제(cleanup)해야 합니다. 하지만 Nix는 모든 패키지를 `/nix/store/<해시>`에 불변(immutable) 상태로 격리 저장하므로, 각 미션 실행 시 해당 미션에 정의된 패키지 조합(Closure)만 메모리에 마운트됩니다.

폴더 구조에 따라 두 가지 계층화 방식을 사용할 수 있습니다.

| 구성 방식 | 구조 | 동작 원리 | 장단점 |
| --- | --- | --- | --- |
| **방식 A: 단일 루트 `flake.nix` + 하위 모듈 임포트** *(제시하신 트리 구조)* | 최상위 `net-lab/flake.nix` 1개만 두고 하위 폴더는 일반 `.nix` 모듈로 구성 | 루트 Flake가 `common/base-node.nix`를 각 미션의 `topology.nix`에 인자로 넘기거나 `imports`로 병합 | **가장 권장.** `flake.lock`이 1개로 통일되며 `nix run .#mission01` 형태로 깔끔하게 실행 |
| **방식 B: 하위 폴더별 다중 `flake.nix**` | `missions/01-l2-ping/flake.nix` 등 각 폴더마다 개별 Flake 배치 | 하위 `flake.nix`의 `inputs`에 상위 루트 Flake(`url = "path:../..";`)를 지정해 공통 설정 상속 | 미션 폴더 단독 배포에는 유리하나, 미션마다 `flake.lock` 파일이 따로 생겨 버전 동기화가 번거로움 |

#### 방식 A의 계층적 합성 예시

공통 패키지는 `base-node.nix`에 한 번만 정의하고, 각 미션에서는 필요한 패키지와 토폴로지만 덮어쓰거나 추가합니다.

```nix
# common/base-node.nix (공통 기반 설정)
{ pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    iproute2
    tcpdump
    curl
    dig
  ];
}
```

```nix
# missions/03-ospf-dynamic/topology.nix (미션 3: 공통 설정 상속 + FRR만 추가)
{ pkgs, ... }:
{
  imports = [ ../../common/base-node.nix ];

  # base-node의 패키지에 frr만 자동 병합됨 (미션 1, 2에는 영향 없음)
  environment.systemPackages = [ pkgs.frr ];

  nodes = {
    rt1 = { interfaces = [ "eth0" "eth1" ]; };
    rt2 = { interfaces = [ "eth0" "eth1" ]; };
  };
}
```

---

### 2. Linux Namespace의 구조: 계층형 vs 독립형

Linux 커널의 네임스페이스는 종류에 따라 계층 여부가 다릅니다.

* **네트워크 네임스페이스(`netns`) — 완전 독립형(Flat):**
* `netns`에는 부모-자식 계층이 없습니다. 새로운 `netns`를 생성하면 호스트나 다른 `netns`의 NIC, IP 주소, 라우팅 테이블, `iptables` 규칙을 전혀 상속받지 않고, `DOWN` 상태의 루프백(`lo`)만 있는 빈 네트워크 스택이 만들어집니다.
* 따라서 Nix 설정은 `base-node.nix` → `topology.nix`로 **계층적으로 합성**되더라도, 실제 실행 시 만들어지는 노드(`cl1`, `sw1`, `rt1`)들은 서로 완전히 격리된 독립 `netns`로 생성됩니다. 노드 간 통신은 반드시 `veth` 페어나 Linux Bridge/OVS로 직접 연결해야 합니다.


* **참고: 계층 구조를 갖는 네임스페이스:**
* `pid`(프로세스 ID)와 `user`(사용자 권한) 네임스페이스는 부모-자식 트리 계층을 갖습니다(부모 `pid` 네임스페이스에서 자식 내부 프로세스를 관찰 가능). 반면 `net`, `mnt`, `uts`는 모두 독립 구조입니다.



#### 런타임 `netns` 정리(Cleanup)에 대한 주의점

Nix 패키지는 수동 cleanup이 필요 없지만, **`ip netns add`로 커널에 등록한 네임스페이스 이름과 `veth` 인터페이스는 커널 전역 객체**이므로 미션 종료 시 정리가 필요합니다.

* **해결 방법:** 미션 실행 스크립트 종료 트랩(`trap cleanup EXIT`)에 `ip netns del`을 넣거나, `unshare --net` 기반으로 노드를 실행하면 해당 셸 프로세스가 종료될 때 커널이 네트워크 네임스페이스와 `veth`를 자동으로 회수합니다.