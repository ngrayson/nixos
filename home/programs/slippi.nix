# Slippi: HM module (declarative settings + Dolphin paths) is imported in `common/system.nix`.
# Launcher entry point: hardened wrapper around upstream `slippi-launcher-desktop`
# (re-symlinks Nix-wrapped Dolphin, clears stale Electron locks / stock overwrites).
# See https://github.com/lytedev/slippi-nix
{
  config,
  lib,
  pkgs,
  slippi-nix-src,
  nixosConfig ? null,
  ...
}: let
  # Activate Feral gamemode while Slippi runs (Tawa), so a match triggers the
  # hyprsunset warmth hold (the gamemode start/end hooks in hosts/Tawa/host.nix)
  # and gamemode's tuning. We must NOT use `gamemoderun`: its LD_PRELOAD leaks
  # into Slippi's bwrap FHS sandbox and aborts sandbox subprocesses on exit
  # (the coredumps that got #217 reverted in #218). Instead we register over
  # D-Bus from the wrapper, which runs outside the sandbox. A no-op on hosts
  # without gamemode (Theseus): no registration, no gamemode closure.
  keepIso = config.slippi-launcher.isoPath == "";

  useGamemode = nixosConfig != null && (nixosConfig.programs.gamemode.enable or false);

  # Upstream pins versions in nvfetcher's _sources and passes each package its `source`.
  sources = pkgs.callPackage "${slippi-nix-src}/_sources/generated.nix" {};
  slippi-launcher-base = pkgs.callPackage "${slippi-nix-src}/packages/slippi-launcher.nix" {source = sources.launcher;};
  slippi-netplay = pkgs.callPackage "${slippi-nix-src}/packages/slippi-netplay.nix" {source = sources.netplay;};
  slippi-netplay-beta = pkgs.callPackage "${slippi-nix-src}/packages/slippi-netplay-beta.nix" {source = sources.netplay-beta;};
  slippi-playback = pkgs.callPackage "${slippi-nix-src}/packages/slippi-playback.nix" {source = sources.playback;};

  slippi-launcher-desktop = pkgs.callPackage "${slippi-nix-src}/packages/slippi-launcher-desktop.nix" {
    inherit (pkgs) formats;
    slippi-launcher = slippi-launcher-base;
    inherit slippi-netplay slippi-netplay-beta slippi-playback;
  };

  # Upstream desktop entry Exec= points at the raw FHS binary (skips symlink seeding).
  # Also: launcher auto-update can leave a real AppImage + Sys/ dir that breaks ln -sfn,
  # and Electron console logging throws unhandled EIO when stdout is a broken pipe.
  slippi-launcher-hardened = pkgs.writeShellApplication {
    name = "slippi-launcher";
    text = ''
      set -euo pipefail
      slippi_dir="''${XDG_CONFIG_HOME:-$HOME/.config}/Slippi Launcher"

      # Drop stale singleton locks from crashed prior runs (dead PID → silent no-op launch).
      lock="$slippi_dir/SingletonLock"
      if [[ -L "$lock" ]]; then
        lock_target="$(readlink "$lock" || true)"
        lock_pid="''${lock_target##*-}"
        if [[ -n "$lock_pid" ]] && ! kill -0 "$lock_pid" 2>/dev/null; then
          rm -f "$lock" "$slippi_dir/SingletonCookie" "$slippi_dir/SingletonSocket"
        fi
      fi

      # Stock auto-update replaces Nix symlinks with a real AppImage + Sys directory.
      # ln -sfn cannot replace a real directory (it nests Sys/Sys instead).
      for rel in \
        netplay/Slippi_Online-x86_64.AppImage \
        netplay/Sys \
        netplay-beta/Slippi_Netplay_Mainline-x86_64.AppImage \
        netplay-beta/Sys \
        playback/Slippi_Playback-x86_64.AppImage \
        playback/Sys
      do
        p="$slippi_dir/$rel"
        if [[ -e "$p" && ! -L "$p" ]]; then
          rm -rf "$p"
        fi
      done
      rm -f "$slippi_dir/netplay/Slippi_Online-x86_64.AppImage.zsync" || true

      # Register this process with Feral gamemode over D-Bus -- NOT gamemoderun,
      # whose LD_PRELOAD would leak into the FHS sandbox below and crash it (#218).
      # The `exec` keeps this same PID, so gamemode holds for the whole session
      # and auto-cleans (firing the `end` hook -> warmth resumes) when the
      # launcher's outer bwrap process exits. Best-effort: never block a launch.
      ${lib.optionalString useGamemode ''
        ${pkgs.systemd}/bin/busctl --user call \
          com.feralinteractive.GameMode /com/feralinteractive/GameMode \
          com.feralinteractive.GameMode RegisterGame i "$$" >/dev/null 2>&1 || true
      ''}
      # Avoid unhandled EIO from electron-log console transport when GUI stdio is closed.
      exec ${lib.getExe slippi-launcher-desktop} "$@" >/dev/null 2>&1
    '';
  };
in {
  slippi-launcher = {
    enable = true;
    # Set your NTSC Melee ISO path here, or via the launcher UI (kept across activations
    # while this stays "", by slippiKeepIsoPath below).
    isoPath = lib.mkDefault "";
  };

  home.packages = [(lib.hiPrio slippi-launcher-hardened)];

  # Override the .desktop from the base launcher package so Albert/menus use the wrapper.
  xdg.desktopEntries.slippi-launcher = {
    name = "Slippi Launcher";
    comment = "Launch Slippi Online, browse and watch saved replays";
    exec = "${lib.getExe slippi-launcher-hardened} %U";
    icon = "slippi-launcher";
    terminal = false;
    categories = ["Game"];
    mimeType = ["x-scheme-handler/slippi" "application/x-slippi"];
    settings = {
      StartupWMClass = "Slippi Launcher";
    };
  };

  # Before HM's clobber check, remove anything at these paths that is not HM's own
  # link: stock auto-update files, and the launcher's own store symlinks (it
  # re-seeds them at startup), which newer HM refuses to overwrite.
  home.activation.slippiRemoveStockDolphin = lib.hm.dag.entryBefore ["checkLinkTargets"] ''
    slippi_dir="$HOME/.config/Slippi Launcher"
    for rel in \
      netplay/Slippi_Online-x86_64.AppImage \
      netplay/Sys \
      netplay-beta/Slippi_Netplay_Mainline-x86_64.AppImage \
      netplay-beta/Sys \
      playback/Slippi_Playback-x86_64.AppImage \
      playback/Sys
    do
      p="$slippi_dir/$rel"
      if [ -L "$p" ]; then
        case "$(readlink "$p")" in
          */home-manager-files/*) ;;
          *) rm -f "$p" ;;
        esac
      elif [ -e "$p" ]; then
        rm -rf "$p"
      fi
    done
    rm -f "$slippi_dir/netplay/Slippi_Online-x86_64.AppImage.zsync" || true
  '';

  # Upstream's settings merge lets Nix win, so an empty isoPath would blank the ISO
  # picked in the launcher UI on every switch. Save it before the merge, restore after.
  home.activation.slippiSaveIsoPath = lib.mkIf keepIso (lib.hm.dag.entryBefore ["slippiLauncherSettings"] ''
    _slippi_iso="$(${lib.getExe pkgs.jq} -r '.settings.isoPath // ""' "$HOME/.config/Slippi Launcher/Settings" 2>/dev/null || true)"
  '');
  home.activation.slippiKeepIsoPath = lib.mkIf keepIso (lib.hm.dag.entryAfter ["slippiLauncherSettings"] ''
    _slippi_settings="$HOME/.config/Slippi Launcher/Settings"
    if [ -n "''${_slippi_iso:-}" ] && [ -f "$_slippi_settings" ]; then
      ${lib.getExe pkgs.jq} --arg iso "$_slippi_iso" '.settings.isoPath = $iso' "$_slippi_settings" > "$_slippi_settings.tmp" \
        && mv "$_slippi_settings.tmp" "$_slippi_settings"
    fi
  '');
}
