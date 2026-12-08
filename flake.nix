{
  description = "Network namespace lab flake";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
  let
    system = "x86_64-linux";
    pkgs = import nixpkgs { inherit system; };
    layers = import ./layers { inherit pkgs; };
  in {
    apps.${system} = {

      # Mission #0: 기본 도구 및 외부 연결 확인
      mission-0 = layers.mkMissionApp {
        name = "mission-0";
        deps = layers.l1;
        body = ''
          echo "[Mission #0] 기본 도구 및 외부 연결 확인"
          require_root

          echo "[*] 'ip' 경로:   $(command -v ip)"
          echo "[*] 'ping' 경로: $(command -v ping)"
          echo "[*] 'tcpdump' 경로: $(command -v tcpdump)"

          echo
          echo "[*] 호스트 네트워크 인터페이스:"
          ip addr show

          echo
          echo "[*] nix.org ping 테스트 (3회):"
          ping -c 3 nix.org
        '';
      };

      # Mission #1: L2 브리지와 ARP/ICMP 캡처
      mission-1 = layers.mkMissionApp {
        name = "mission-1";
        deps = layers.l1;
        body = ''
          echo "[Mission #1] L2 브리지와 ARP/ICMP 캡처"
          require_root
          cleanup_all

          # 1) 네임스페이스 생성
          mk_ns sw
          mk_ns h1
          mk_ns h2

          # 2) veth 쌍 생성 및 배치
          ip link add h1-eth0 type veth peer name h1-sw
          ip link add h2-eth0 type veth peer name h2-sw
          ip link set h1-sw netns sw
          ip link set h2-sw netns sw
          ip link set h1-eth0 netns h1
          ip link set h2-eth0 netns h2
          ip netns exec h1 ip link set h1-eth0 up
          ip netns exec h2 ip link set h2-eth0 up

          # 3) 브리지 구성
          mk_bridge sw br0 h1-sw h2-sw

          # 4) IP 할당
          set_ip h1 h1-eth0 10.0.0.1/24
          set_ip h2 h2-eth0 10.0.0.2/24

          # 5) 캡처 시작
          echo "[*] h1-eth0에서 ARP/ICMP 캡처 시작..."
          ip netns exec h1 tcpdump -i h1-eth0 -n -e arp or icmp \
            -w "$LAB_RUN/capture.pcap" &
          TCPDUMP_PID=$!
          sleep 1

          # 6) ping 실행
          echo "[*] h1 → h2 ping (2회)"
          ip netns exec h1 ping -c 2 10.0.0.2 || true

          # 7) 캡처 종료 및 결과 출력
          kill $TCPDUMP_PID 2>/dev/null || true
          wait $TCPDUMP_PID 2>/dev/null || true
          echo
          echo "[*] 캡처 요약:"
          tcpdump -r "$LAB_RUN/capture.pcap" -n -e

          echo
          echo "[*] h1 ARP 테이블:"
          ip netns exec h1 ip neigh
        '';
      };

      # 기본 앱 (선택)
      default = self.apps.${system}.mission-1;
    };

    # (선택) 개발 셸
    devShells.${system}.default = pkgs.mkShell {
      packages = layers.l4;
    };
  };
}
