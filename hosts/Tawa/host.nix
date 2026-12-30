# Tawa (desktop) — hostname, AMD, SDDM xrandr. Intel desktop, no LUKS.
{
  config,
  pkgs,
  lib,
  ...
}: {
  imports = [
    ../../common/tailscale.nix
    (import ../../common/nix-maintenance.nix {
      dates = "weekly";
      deleteOlderThan = "30d";
      configurationLimit = 15;
    })
    # Jellyfin lives on Hearth (`hosts/Hearth/jellyfin.nix`). This file stays
    # on disk; the import list is the switch. Do not copy /var/lib/jellyfin.
    ./docker.nix
    ./obs.nix
    ./lan.nix
    ./yubikey.nix
  ];

  networking.hostName = "Tawa";
  # Compatibility baseline from Tawa's original installation; do not bump with NixOS releases.
  system.stateVersion = "25.11";

  # Discrete AMD (RX 6700 class): explicit X / XWayland DDX; see NixOS Steam wiki / gaming guides.
  services.xserver.videoDrivers = ["amdgpu"];
  # NTSYNC gives Proton/Wine kernel-native NT sync primitives (lower overhead,
  # steadier frame pacing for WoW). Built as a module in the 7.x kernel but not
  # autoloaded; GE-Proton11 enables it by default (opt out: PROTON_NO_NTSYNC=1)
  # once /dev/ntsync exists.
  boot.kernelModules = ["ntsync"];
  # The 990 PRO dropped off the bus with zero drive-side errors and took root with it
  # (card tawa-panicked-when-its-root-nvme-dropped-off-the-bus); APST off rules out a PS3/PS4 wake stall.
  boot.kernelParams = ["nvme_core.default_ps_max_latency_us=0"];
  programs.gamemode.enable = true;
  # While a game holds gamemode, freeze the screen warmth instead of letting the
  # 30s scheduler push mid-match (each CTM push is a frame hitch; see
  # documentation/hyprsunset-lag-diagnosis.md). `pause` sets a hold override and
  # `resume` clears it, easing back to the schedule on exit.
  programs.gamemode.settings.custom = let
    # The same script the HM module builds; with home-manager.useGlobalPkgs this
    # is the identical store path as ~/.nix-profile/bin/hypr-sunset-ctl. Absolute
    # on purpose: nixpkgs mkForces gamemoded.service's PATH to a pkexec-only
    # linkFarm, so a bare `hypr-sunset-ctl` would silently never run.
    sunsetCtl = lib.getExe (import ../../home/services/hyprsunset/scripts.nix {inherit pkgs lib;}).ctl;
  in {
    start = "${sunsetCtl} pause";
    end = "${sunsetCtl} resume";
  };
  # gamemoded is a long-lived user service that reads /etc/gamemode.ini once at
  # startup, so a switch that rewrites the file leaves the running daemon on the
  # old config until a reboot or manual restart (the custom hooks above stay
  # inert). Restart it when — and only when — the generated ini changes, so a
  # routine switch never touches a daemon that's mid-match holding gamemode.
  systemd.user.services.gamemoded.restartTriggers = [
    config.environment.etc."gamemode.ini".source
  ];

  # Plasma 6 sets SDDM to the Wayland greeter (KWin) by default. That path never runs
  # `services.xserver.displayManager.setupCommands`, so xrandr cannot shrink the login to one output.
  services.displayManager.sddm.wayland.enable = lib.mkForce false;

  # SDDM X11 greeter: turn off side outputs so Breeze only appears on the center panel.
  # Connector names must match `xrandr` (use a TTY/login session: `DISPLAY=:0 xrandr -q`).
  services.xserver.displayManager.setupCommands = lib.mkAfter ''
    XRANDR=${pkgs.xorg.xrandr}/bin/xrandr
    LOG=/tmp/sddm-xsetup-xrandr.log
    {
      echo "--- $(date)"
      "$XRANDR" --query || true
      QUERY="$("$XRANDR" --query 2>/dev/null)" || exit 0
      for o in DP-3 DP-1; do
        echo "$QUERY" | ${pkgs.gnugrep}/bin/grep -q "^$o connected" && "$XRANDR" --output "$o" --off || true
      done
      if echo "$QUERY" | ${pkgs.gnugrep}/bin/grep -q "^HDMI-A-1 connected"; then
        "$XRANDR" --output HDMI-A-1 --auto --primary || true
      fi
      echo "--- after ---"
      "$XRANDR" --query || true
    } >>"$LOG" 2>&1
  '';
}
