{
  description = "NixOS configurations for Tawa, Theseus, Hearth, Go3, and cloud hosts";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-hardware.url = "github:NixOS/nixos-hardware/master";

    stylix = {
      url = "github:nix-community/stylix/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Master tracks nixpkgs; follows our 26.05 pin. Lockfile holds the rev.
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    slippi-nix = {
      url = "github:lytedev/slippi-nix";
      flake = false;
    };

    vortix.url = "github:Harry-kp/vortix/fbd3b431e3372cdefb16a72920a809c865ba8029";

    # Declarative Flatpak installs (services.flatpak.packages). Pure modules,
    # no nixpkgs input to follow. Used by hosts/Theseus/sober.nix.
    nix-flatpak.url = "github:gmodena/nix-flatpak/?ref=v0.7.0";
  };

  outputs = inputs @ {
    nixpkgs,
    home-manager,
    nixos-hardware,
    ...
  }: let
    system = "x86_64-linux";
    unstablePkgs = import inputs.nixpkgs-unstable {
      inherit system;
      config.allowUnfree = true;
    };
    mkHost = modules:
      nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = {inherit inputs unstablePkgs;};
        modules =
          [
            home-manager.nixosModules.home-manager
          ]
          ++ modules;
      };
  in rec {
    nixosConfigurations = {
      Tawa = mkHost [
        ./hosts/Tawa/configuration.nix
      ];

      Theseus = mkHost [
        nixos-hardware.nixosModules.framework-amd-ai-300-series
        ./hosts/Theseus/configuration.nix
      ];

      Hearth = mkHost [
        nixos-hardware.nixosModules.microsoft-surface-common
        ./hosts/Hearth/configuration.nix
      ];

      Go3 = mkHost [
        nixos-hardware.nixosModules.microsoft-surface-common
        ./hosts/Go3/configuration.nix
      ];

      Gcp = mkHost [
        ./hosts/Gcp/configuration.nix
      ];
    };

    formatter.${system} = nixpkgs.legacyPackages.${system}.alejandra;

    # The home.wizt.org dashboard as a standalone build target, so a CSS or JSX
    # change can be deployed with scripts/hearth-intranet-deploy.sh instead of a
    # whole `hearth-deploy switch` (full host evaluation, build, closure copy and
    # activation for a one-line tweak). hosts/Hearth/caddy.nix imports the exact
    # same file, so this output and the switch can never disagree about what the
    # dashboard is.
    #
    # `nix build .#hearth-intranet` needs --impure: the derivation reads the
    # gitignored per-widget config.nix through builtins.getEnv NIXOS_DIR (see
    # hosts/Hearth/intranet/config/default.nix).
    packages.${system}.hearth-intranet = import ./hosts/Hearth/intranet-package.nix {
      pkgs = import nixpkgs {
        inherit system;
        # Mirrors common/base.nix so this resolves the same package set the
        # host does. Nothing here is unfree; the flag only keeps the two
        # evaluations from diverging if that ever changes.
        config.allowUnfree = true;
      };
    };

    # Hostname-only evals, not toplevel. A full nixosSystem closure is too
    # heavy for 8 GB Conveyor codespaces; this still fails `nix flake check`
    # if any host module graph cannot evaluate.
    checks.${system} = let
      pkgs = nixpkgs.legacyPackages.${system};
      # Assert at eval time so `nix flake check --no-build` actually fails.
      checkHost = name: expected: let
        got = nixosConfigurations.${name}.config.networking.hostName;
      in
        assert nixpkgs.lib.assertMsg (got == expected)
        "nixosConfigurations.${name}.config.networking.hostName is '${got}', want '${expected}'";
          pkgs.runCommand "check-${name}-hostname" {} ''
            touch "$out"
          '';
    in {
      tawa-hostname = checkHost "Tawa" "Tawa";
      theseus-hostname = checkHost "Theseus" "Theseus";
      hearth-hostname = checkHost "Hearth" "Hearth";
      go3-hostname = checkHost "Go3" "Go3";
      gcp-hostname = checkHost "Gcp" "Gcp";

      # Nothing else in `checks` looks at style, so formatting drift survives
      # review and then taxes the next card that touches the file: on
      # 2026-09-01 `caddy.nix` and eleven other tracked files had fallen out of
      # alejandra, and reformatting the one block a card needed dragged an
      # unrelated hunk in with it. Unlike the hostname checks above this one
      # only parses the tree rather than evaluating a host closure, so the 8 GB
      # codespace constraint noted there does not apply.
      #
      # Scoped to `inputs.self`, which is git-tracked files only — the
      # gitignored per-widget `hosts/Hearth/intranet/config/*/config.nix` files
      # are deliberately outside it. `nix flake check --no-build` never builds
      # and so never runs this, so to get the same answer without a build,
      # mirror that scope explicitly:
      #
      #   git ls-files -z '*.nix' | xargs -0 nix run nixpkgs#alejandra -- --check
      #
      # Do NOT reach for `nix fmt -- --check .` here. It hands alejandra a
      # working-directory path, and alejandra has no notion of .gitignore, so it
      # walks the per-widget config files this check cannot see. Observed
      # 2026-09-02: it reported two of them as needing formatting while this
      # check itself exited 0. They are hand-edited operator config that nothing
      # keeps alejandra-clean, so the two commands agree only by luck.
      formatting =
        pkgs.runCommand "check-formatting" {
          nativeBuildInputs = [pkgs.alejandra];
        } ''
          alejandra --check ${inputs.self}
          touch "$out"
        '';

      # Deterministic script-level tests for the hyprsunset scheduler. Imports
      # the SAME home/services/hyprsunset/scripts.nix the user session runs and
      # drives hypr-sunset-apply/ctl against a scratch tree with a stub hyprctl
      # (via the HYPR_SUNSET_* env hooks), so a green check proves the exact
      # scripts on the display still push only when they should. No compositor,
      # no real gamma writes. `tests/hypr-sunset/run.sh` also runs directly on a
      # host. TZ is pinned to match the fixed NYC test coordinates so sunrise/
      # sunset order sanely regardless of the host clock; tzdata is supplied so
      # the sandbox can resolve it.
      hypr-sunset-tests = let
        sunset = import ./home/services/hyprsunset/scripts.nix {
          inherit pkgs;
          lib = pkgs.lib;
        };
      in
        pkgs.runCommand "hypr-sunset-tests" {
          nativeBuildInputs = [pkgs.bash pkgs.coreutils pkgs.jq pkgs.gawk];
          HYPR_SUNSET_APPLY_BIN = pkgs.lib.getExe sunset.apply;
          HYPR_SUNSET_CTL_BIN = pkgs.lib.getExe sunset.ctl;
          TZ = "America/New_York";
          TZDIR = "${pkgs.tzdata}/share/zoneinfo";
        } ''
          export HOME="$(mktemp -d)"
          export XDG_RUNTIME_DIR="$(mktemp -d)"
          bash ${./tests/hypr-sunset/run.sh}
          touch "$out"
        '';

      # refuse_shared_deploy_paths in scripts/hearth-deploy.sh against a scratch
      # repo with a bare origin: committed/uncommitted/untracked shared changes,
      # the trailer and env overrides, and a missing origin/main (must refuse).
      hearth-deploy-guard-tests =
        pkgs.runCommand "hearth-deploy-guard-tests" {
          nativeBuildInputs = [pkgs.bash pkgs.coreutils pkgs.git pkgs.gnugrep pkgs.gnused pkgs.findutils];
        } ''
          export HOME="$(mktemp -d)"
          bash ${./tests/hearth-deploy/guard.sh} ${./scripts/hearth-deploy.sh} "$(mktemp -d)"
          touch "$out"
        '';

      # The Hearth calendar ICS merger (hosts/Hearth/intranet-calendar-merge.py):
      # folded lines keep their space, wrappers drop, events are tagged by feed.
      hearth-calendar-tests =
        pkgs.runCommand "hearth-calendar-tests" {
          nativeBuildInputs = [pkgs.python3];
        } ''
          python3 -W error ${./tests/hearth-calendar/test_merge.py} ${./hosts/Hearth/intranet-calendar-merge.py}
          touch "$out"
        '';

      # The Hearthchime weather heads-up (hosts/Hearth/weather-alert.py): hour
      # ranges from the hourly forecast, past hours dropped; no network.
      hearth-weather-alert-tests =
        pkgs.runCommand "hearth-weather-alert-tests" {
          nativeBuildInputs = [pkgs.python3];
        } ''
          python3 -W error ${./tests/hearth-weather-alert/test_alert.py} ${./hosts/Hearth/weather-alert.py}
          touch "$out"
        '';

      # Scrying Orb inbox/due-date parsing (pkgs/scry/task.mjs); no network.
      scry-task-tests =
        pkgs.runCommand "scry-task-tests" {
          nativeBuildInputs = [pkgs.nodejs];
        } ''
          cp ${./pkgs/scry/task.mjs} task.mjs
          cp ${./pkgs/scry/task.test.mjs} task.test.mjs
          node --test task.test.mjs
          touch "$out"
        '';

      # Drives Hearth's Go3 battery alert (hosts/Hearth/go3-battery-alert/
      # script.nix) through its once-per-episode state machine with a fake
      # readout, a fixed clock and a dry run — no Go3, no webhook.
      hearth-go3-battery-alert-tests = let
        alert = import ./hosts/Hearth/go3-battery-alert/script.nix {inherit pkgs;};
      in
        pkgs.runCommand "hearth-go3-battery-alert-tests" {
          nativeBuildInputs = [pkgs.bash pkgs.coreutils pkgs.gnugrep pkgs.diffutils];
          HEARTH_GO3_BATTERY_ALERT_BIN = pkgs.lib.getExe alert;
        } ''
          bash ${./tests/hearth-go3-battery-alert/run.sh}
          touch "$out"
        '';
    };
  };
}
