제공해주신 `netns.nix`와 `default.nix`의 구조를 보니, 체계적으로 네트워크 랩을 설계하고 계시네요. 이제 이 두 파일을 기반으로 `flake.nix`를 작성하여 Mission #0과 #1을 실행하는 방법을 단계별로 안내해 드리겠습니다.

### 1단계: Flake의 기본 원리 이해 및 실험적 기능 활성화

`flake.nix`는 프로젝트의 의존성과 출력을 선언적으로 정의하는 파일입니다. `default.nix`에서 만든 `mkMissionApp` 함수를 사용하여 각 미션을 독립적인 실행 파일로 만들 것입니다.

Ubuntu에서 Nix Flake를 사용하려면 먼저 `flakes`와 `nix-command` 실험적 기능을 활성화해야 합니다.

```bash
# ~/.config/nix/nix.conf 파일에 다음 내용을 추가합니다.
mkdir -p ~/.config/nix
echo "experimental-features = nix-command flakes" >> ~/.config/nix/nix.conf

# Nix 데몬을 재시작합니다. (multi-user 설치의 경우)
sudo systemctl restart nix-daemon.service
```

### 2단계: `flake.nix` 작성

프로젝트 루트(`~/network-lab`)에 `flake.nix` 파일을 생성하고 아래 내용을 작성합니다. `default.nix`에서 정의한 `l1` 레이어와 `mkMissionApp` 함수를 가져와 사용합니다.

```nix
{
  description = "Network namespace lab flake";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      layers = import ./layers { inherit pkgs; };
    in {
      # Mission #0: 기본 도구 및 외부 연결 확인
      apps.${system}.mission-0 = layers.mkMissionApp {
        name = "mission-0";
        deps = layers.l1; # iproute2, iputils 등 기본 도구
        body = ''
          echo "[Mission #0] 기본 도구 및 외부 연결 확인"
          require_root

          # 기본 도구 확인
          echo "[*] 'ip' 명령어 위치: $(command -v ip)"
          echo "[*] 'ping' 명령어 위치: $(command -v ping)"

          # 호스트 네트워크 인터페이스 탐색
          echo "[*] 호스트 네트워크 인터페이스:"
          ip addr show

          # 외부 연결 확인 (nix.org)
          echo "[*] nix.org로 ping 테스트 (3회):"
          ping -c 3 nix.org
        '';
      };

      # Mission #1: L2 브리지 및 ARP/ICMP 캡처
      apps.${system}.mission-1 = layers.mkMissionApp {
        name = "mission-1";
        deps = layers.l1; # tcpdump, iproute2 등
        body = ''
          echo "[Mission #1] L2 브리지와 ARP/ICMP 캡처"
          require_root
          cleanup_all

          # 1. 네임스페이스 및 브리지 생성
          mk_ns "sw"   # 스위치 역할을 할 네임스페이스
          mk_ns "h1"   # 호스트 1
          mk_ns "h2"   # 호스트 2

          # 2. 브리지 생성 및 포트 연결
          # 호스트 1과 2를 연결할 veth 쌍 생성
          ip link add h1-eth0 type veth peer name h1-sw
          ip link add h2-eth0 type veth peer name h2-sw

          # veth의 스위치 쪽 끝을 'sw' 네임스페이스로 이동
          ip link set h1-sw netns sw
          ip link set h2-sw netns sw

          # 'sw' 네임스페이스 안에 브리지 'br0' 생성 및 포트 연결
          mk_bridge "sw" "br0" "h1-sw" "h2-sw"

          # 호스트 쪽 veth를 각 네임스페이스로 이동하고 UP
          ip link set h1-eth0 netns h1
          ip link set h2-eth0 netns h2
          ip netns exec h1 ip link set h1-eth0 up
          ip netns exec h2 ip link set h2-eth0 up

          # 3. IP 주소 할당 (같은 서브넷)
          set_ip "h1" "h1-eth0" "10.0.0.1/24"
          set_ip "h2" "h2-eth0" "10.0.0.2/24"

          # 4. tcpdump를 백그라운드로 실행하여 ARP/ICMP 캡처
          echo "[*] h1-eth0에서 ARP/ICMP 패킷 캡처 시작..."
          ip netns exec h1 tcpdump -i h1-eth0 -n -e arp or icmp -w /tmp/netlab/capture.pcap &
          TCPDUMP_PID=$!
          sleep 1 # 캡처 준비 대기

          # 5. h1에서 h2로 ping (ARP 요청/응답 및 ICMP 발생)
          echo "[*] h1에서 h2로 ping (2회):"
          ip netns exec h1 ping -c 2 10.0.0.2

          # 캡처 중지 및 결과 확인
          kill $TCPDUMP_PID
          echo "[*] 캡처된 패킷 요약:"
          tcpdump -r /tmp/netlab/capture.pcap -n -e

          # 6. ARP 테이블 확인
          echo "[*] h1의 ARP 테이블:"
          ip netns exec h1 ip neigh
        '';
      };

      # 기본 앱 (선택 사항)
      apps.${system}.default = self.apps.${system}.mission-1;
    };
}
```

### 3단계: Mission #0 실행 및 보고서 작성

터미널에서 다음 명령어를 실행합니다.

```bash
sudo nix run .#mission-0
```

**예상 출력 및 보고서 작성 포인트:**
*   `ip`와 `ping` 명령어의 경로가 출력되어 도구가 올바르게 설치되었음을 확인합니다.
*   `ip addr show`를 통해 호스트 Ubuntu의 네트워크 인터페이스(예: `eth0`, `lo`)를 확인할 수 있습니다.
*   `nix.org`로의 ping이 성공하면 외부 네트워크 연결이 정상임을 확인합니다.
*   **보고서에는** 실행한 명령어, 출력 결과(특히 ping 응답 시간), 그리고 이를 통해 확인한 내용(도구 설치 상태, 네트워크 연결성)을 정리하세요.

### 4단계: Mission #1 실행 및 보고서 작성

```bash
sudo nix run .#mission-1
```

**예상 출력 및 보고서 작성 포인트:**
*   스크립트는 `sw`, `h1`, `h2` 세 개의 네임스페이스와 `br0` 브리지를 생성합니다.
*   `tcpdump`가 `h1-eth0` 인터페이스에서 패킷을 캡처합니다. `ping` 실행 시 **ARP 요청/응답**과 **ICMP Echo Request/Reply** 패킷이 캡처된 것을 확인할 수 있습니다.
*   `tcpdump -r` 명령으로 캡처 파일의 내용을 요약하여 보여줍니다.
*   `ip neigh` 명령으로 `h1`의 ARP 테이블에 `h2`의 IP와 MAC 주소 매핑이 추가된 것을 확인할 수 있습니다.
*   **보고서에는** 네트워크 토폴로지 설명, 캡처된 패킷의 종류와 의미(ARP가 MAC 주소를 해석하는 과정, ICMP가 실제 연결을 테스트하는 과정), 그리고 ARP 테이블 변화를 포함하세요.

### 추가 팁: `nix develop` 활용

`flake.nix`에 `devShells`를 추가하면, 모든 미션 도구가 포함된 개발 환경을 대화형으로 사용할 수 있습니다. `flake.nix`의 `outputs`에 다음을 추가해 보세요.

```nix
devShells.${system}.default = pkgs.mkShell {
  packages = layers.l4; # 모든 레이어의 도구 포함
};
```

이후 `nix develop` 명령으로 셸에 진입하면, 스크립트 작성이나 수동 테스트를 보다 편리하게 진행할 수 있습니다.
