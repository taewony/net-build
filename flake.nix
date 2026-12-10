{
  description = "Linux Network Namespace Lab";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
      };

      layers = import ./layers/default.nix {
        inherit pkgs;
      };

    in {
      # 실습에 필요한 패키지 모음
      packages.${system} = {
        l1 = pkgs.buildEnv {
          name = "network-l1";
          paths = layers.l1;
        };

        l2 = pkgs.buildEnv {
          name = "network-l2";
          paths = layers.l2;
        };

        l3 = pkgs.buildEnv {
          name = "network-l3";
          paths = layers.l3;
        };

        l4 = pkgs.buildEnv {
          name = "network-l4";
          paths = layers.l4;
        };

        # Mission #1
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
  
        default = self.packages.${system}.l1;
      };

      # 실행 가능한 애플리케이션
      apps.${system} = {
        ip = {
          type = "app";
          program = "${self.packages.${system}.l1}/bin/ip";
        };

        ping = {
          type = "app";
          program = "${self.packages.${system}.l1}/bin/ping";
        };
      };

      # 개발 환경
      devShells.${system}.default =
        pkgs.mkShell {
          packages = layers.l1;
        };

      # Flake 자체 검증
      checks.${system}.default =
        pkgs.runCommand "network-lab-check" {} ''
          test -x ${self.packages.${system}.l1}/bin/ip
          test -x ${self.packages.${system}.l1}/bin/ping
          touch $out
        '';
    };
}
