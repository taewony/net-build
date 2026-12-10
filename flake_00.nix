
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

        default = self.packages.${system}.l1;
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
