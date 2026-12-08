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
