# Tawa/Theseus desktop stack (Plymouth, SDDM, Plasma, Hyprland, Steam, Slippi,
# VPN, Home Manager). Hearth uses media-desktop.nix; Gcp uses server.nix.
# Do not import this from Hearth or Gcp.
{
  config,
  inputs,
  pkgs,
  lib,
  ...
}: let
  # Plymouth: single TTF via FreeType — Nerd Fonts much smaller than Iosevka (~13 MiB → ~2.4 MiB).
  plymouthNerdFontPkg = pkgs.nerd-fonts.heavy-data;
  plymouthNerdFontRelPath = "share/fonts/truetype/NerdFonts/HeavyData/HeavyDataNerdFont-Regular.ttf";
  plymouthNerdFontSrc = "${plymouthNerdFontPkg}/${plymouthNerdFontRelPath}";
  plymouthValidatedNerdFont =
    pkgs.runCommand "plymouth-nerd-font-validated" {
      nativeBuildInputs = [pkgs.fontconfig];
    } ''
      fc-validate "${plymouthNerdFontSrc}" || {
        echo "fc-validate failed: Plymouth font is not a valid fontconfig outline font"
        exit 1
      }
      install -Dm444 "${plymouthNerdFontSrc}" "$out/font.ttf"
    '';

  sddmThemeBreezeLogin = import ../common/sddm-breeze-login.nix {inherit pkgs;};
  slippi-nix-src = inputs.slippi-nix;
  appimageRunWithCurl = import ../common/appimage-run-curl.nix {inherit pkgs;};
in {
  imports = [
    ../common/base.nix
    ../common/mime.nix
    ../common/albert-overlay.nix
    ../common/hyprland-overlay.nix
    # Slippi NixOS module: udev/runtime tuning for official GameCube USB adapter input.
    "${slippi-nix-src}/modules/nixos/gamecube-controller-adapter.nix"
    ../common/vpn-vortix.nix
  ];

  # Required for Stylix GTK theming via Home Manager (`gtk` target).
  programs.dconf.enable = true;

  # Location source for the screen-warmth scheduler (home/services/hyprsunset.nix),
  # which needs sunrise/sunset for here rather than a hardcoded latitude. This
  # was already true on Tawa, but only as a side effect of the desktop stack
  # pulling geoclue in -- stated explicitly so removing Plasma later cannot
  # silently take the sun times with it.
  services.geoclue2.enable = true;

  # Bootloader.
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Use latest kernel.
  boot.kernelPackages = pkgs.linuxPackages_latest;

  # Graphical boot splash — Black HUD (adi1090x); Nerd Font face (see plymouthNerdFont* in let)
  boot.plymouth.enable = true;
  boot.plymouth.theme = "black_hud";
  boot.plymouth.themePackages = [
    (pkgs.adi1090x-plymouth-themes.override {selected_themes = ["black_hud"];})
  ];
  boot.plymouth.font = "${plymouthValidatedNerdFont}/font.ttf";

  # systemd in initrd: better Plymouth + LUKS ask-password integration than stage-1 script alone.
  boot.initrd.systemd.enable = true;

  # Enable networking
  networking.networkmanager.enable = true;

  # Fingerprint: SDDM uses `auth substack login` (see nixpkgs sddm module), so `login.fprintAuth`
  # gates graphical login too — not only `sddm.fprintAuth`. Keep login fingerprint off to avoid
  # the ~30s fprintd wait before password is accepted; sudo / polkit / lock screen still use the reader.
  security.pam.services = {
    login.fprintAuth = false;
  };

  security.polkit.enable = true;

  services.power-profiles-daemon.enable = true;
  services.fwupd.enable = true;
  # udev rules so the user can flash QMK keyboard bootloaders (DFU/UF2/Caterina) without sudo.
  hardware.keyboard.qmk.enable = true;
  powerManagement.enable = true;

  # Laptop-only: eDP backlight can return from s2idle dark. The user session
  # cannot write these sysfs nodes (root-owned), so re-assert here as root.
  # Tawa is a desktop — do not run this, and do not suspend on lid close.
  # Theseus hibernate.nix mkForce's HandleLidSwitch* to suspend-then-hibernate.
  powerManagement.resumeCommands = lib.mkIf (config.networking.hostName == "Theseus") ''
    for bl in /sys/class/backlight/*; do
      [ -e "$bl/brightness" ] || continue
      if [ -e "$bl/bl_power" ]; then
        echo 0 > "$bl/bl_power" || true
      fi
      level="$(cat "$bl/brightness")" || continue
      echo "$level" > "$bl/brightness" || true
    done
  '';

  services.logind.settings = {
    Login = {
      HandleLidSwitch =
        if config.networking.hostName == "Theseus"
        then "suspend"
        else "ignore";
      HandleLidSwitchExternalPower =
        if config.networking.hostName == "Theseus"
        then "suspend"
        else "ignore";
      HandleLidSwitchDocked = "ignore";
      # Default short-press poweroff is easy to hit while probing a black screen after
      # resume, which shuts the machine down mid-session. Require a deliberate hold.
      HandlePowerKey = "ignore";
      HandlePowerKeyLongPress = "poweroff";
    };
  };

  hardware.bluetooth.enable = true;
  hardware.bluetooth.powerOnBoot = true;
  # GTK bluetooth manager for the quickshell bluetooth pill. The module (not just the package)
  # is needed: pairing goes through blueman's root mechanism over system dbus + polkit.
  services.blueman.enable = true;

  services.xserver.enable = true;

  services.displayManager.sddm.enable = true;
  services.displayManager.sddm.theme = "breeze-login";
  services.displayManager.sddm.settings.Theme = {
    CursorTheme = "breeze_cursors";
    CursorSize = 24;
  };
  services.desktopManager.plasma6.enable = true;
  # Hyprland (Wayland) default; KDE still available as plasma / plasmax11 at SDDM.
  # The session runs through start-hyprland, which relaunches a crashed
  # compositor in --safe-mode on a generic recovery config: kept on purpose,
  # see documentation/hyprland-safe-mode-relaunch.md (and do not press "Load
  # config" in that dialog -- log out and back in).
  programs.hyprland.enable = true;
  services.displayManager.defaultSession = "hyprland";

  # drkonqi is KDE's crash dialog, pulled in by plasma6 above. Under Hyprland it
  # aborts on every coredump it is handed, and its own abort IS a coredump, so it
  # feeds itself at ~2/s until the user systemd manager starves -- that is what
  # failed `os-rebuild switch` on Tawa on 2026-09-07 ("Failed to start user unit
  # sound.target: Remote peer disconnected" -> "user activation for wiz failed").
  #
  # This is the system-side unit that ferries each coredump into the user
  # session (WantedBy=systemd-coredump@.service). Masking it means no drkonqi
  # launcher ever starts, so there is nothing to race and nothing to starve.
  # Masked here rather than at the user socket so the crash never crosses the
  # system/user boundary at all. Trade-off, accepted: no crash dialog in a real
  # Plasma session either.
  systemd.services."drkonqi-coredump-processor@".enable = false;

  # coredump.conf defaults to unbounded storage. The loop above left 4.1 GB of
  # cores behind; cap it so the next runaway cannot fill / unattended.
  systemd.coredump.settings.Coredump.MaxUse = "1G";

  # Prefer Hyprland for screencast/Wayland; GTK + KDE portals stay available (Plasma still installed).
  xdg.portal.config.common.default = ["hyprland" "gtk" "kde"];

  services.xserver.xkb = {
    layout = "us";
    variant = "";
  };

  services.printing.enable = true;

  # Volume monitoring and trash for GTK: the gtk portal's file chooser (Firefox, GIMP) shows
  # removable drives only through gvfs. Dolphin does not need it — Solid talks to udisks2 directly.
  services.gvfs.enable = true;

  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    # Desktop speakers echo on calls with every mic, even the DJI clip-on lav (2026-11-01),
    # and Discord's own echo cancellation either lets it through or cuts speech. WebRTC AEC
    # here uses the default sink's monitor as the reference: pick "Echo-cancelled mic" as
    # the input in Discord/games, with the app's own echo cancellation off.
    # The DJI USB mic (priority.driver 2109) outranked the built-in output (1009), so it drove
    # the graph and the output followed on a different clock: `front:0p ... resync` in the
    # journal (scratchy game audio) and an AEC fed two free-running clocks (it emitted pure
    # silence, 2026-11-05). Make the speakers the driver; the mic is resampled to them.
    wireplumber.extraConfig."51-speakers-drive" = {
      "monitor.alsa.rules" = [
        {
          matches = [{"node.name" = "alsa_output.pci-0000_00_1f.3.analog-stereo";}];
          actions.update-props."priority.driver" = 3000;
        }
      ];
    };
    extraConfig.pipewire."60-echo-cancel" = {
      "context.modules" = [
        {
          name = "libpipewire-module-echo-cancel";
          args = {
            "library.name" = "aec/libspa-aec-webrtc";
            "monitor.mode" = true;
            # Both default on and cut near-end speech during double-talk; Discord/Krisp
            # already does noise suppression. AEC3's own suppressor is not tunable here.
            "aec.args" = {
              "webrtc.transient_suppression" = false;
              "webrtc.noise_suppression" = false;
            };
            "source.props" = {
              "node.name" = "echo-cancel-source";
              "node.description" = "Echo-cancelled mic";
            };
          };
        }
      ];
    };
  };
  services.libinput.enable = true;

  # Make Nerd font families available system-wide so Qt/Quickshell can resolve icon glyphs.
  fonts.packages = with pkgs; [
    nerd-fonts.iosevka-term-slab
  ];

  users.users.wiz = {
    isNormalUser = true;
    description = "Nick G";
    extraGroups = ["networkmanager" "wheel"];
    packages = with pkgs; [
      kdePackages.kate
    ];
  };

  home-manager = {
    useGlobalPkgs = true;
    backupFileExtension = "hm-backup";
    extraSpecialArgs = {
      inherit slippi-nix-src;
      stylixModule = inputs.stylix.homeModules.stylix;
    };
    users.wiz = {
      imports = [
        ../home.nix
        "${slippi-nix-src}/modules/home-manager/default.nix"
      ];
    };
  };

  # Firefox: `ui.systemUsesDarkTheme=1` (NixOS `programs.firefox.preferences`) forces Gecko’s
  # built‑in dark chrome (e.g. tab strip ~#222D32), not Stylix GTK — tabs stay “wrong” vs Izar.
  # Leave unset so “System theme” follows GTK/Stylix (`headerbar_bg_color` / void from gtk.css).
  programs.firefox.enable = true;

  programs.steam = {
    enable = true;
    # These three openFirewall toggles are the sole source of the LAN gaming
    # ports on Tawa and Theseus: 27015/27036/27037/27040 tcp and
    # 27015/27036/10400/10401 udp. Audited 2026-09-05 by tracing
    # networking.firewall.allowed*Ports.definitionsWithLocations back to
    # nixpkgs programs/steam.nix — every one resolves here, none are stray, and
    # in particular 10400/10401 are Steam's (Remote Play), not Slippi's; Slippi
    # netplay opens no inbound port. Deliberately kept: Steam Remote Play,
    # in-home streaming and LAN game transfers are core LAN-by-design uses.
    remotePlay.openFirewall = true;
    dedicatedServer.openFirewall = true;
    localNetworkGameTransfers.openFirewall = true;
    # Inside Steam FHS so `gamescope … %command%` / `mangohud %command%` resolve (wiki / DeepWiki).
    extraPackages = with pkgs; [gamescope mangohud];
    extraCompatPackages = with pkgs; [proton-ge-bin];
  };

  programs.zsh.enable = true;
  users.users.wiz.shell = pkgs.zsh;
  users.defaultUserShell = pkgs.zsh;

  programs.nix-ld.enable = true;
  programs.nix-ld.libraries = with pkgs; [
    stdenv.cc.cc
    zlib
    openssl
    # FHS-tarball JDKs (mise's Temurin, pinned by ~/Stellarium/projects/games/
    # foundation as `java = "temurin-21"`) dlopen lib/libawt_xawt.so, whose
    # DT_NEEDED X11 libraries live nowhere on NixOS. Without these Paper logs
    # "You are using a headless JRE distribution" and exits 0 -- a clean exit,
    # so the supervisor above it reports no error at all and just backs off.
    xorg.libX11
    xorg.libXext
    xorg.libXrender
    xorg.libXtst
    xorg.libXi
    # libjsound.so -- the only other unresolved DT_NEEDED anywhere in the
    # Temurin tree. Paper does not need it; included so the JDK is fully clean.
    alsa-lib
  ];

  programs.appimage = {
    enable = true;
    binfmt = true;
    package = appimageRunWithCurl;
  };

  environment.systemPackages =
    [sddmThemeBreezeLogin]
    ++ (with pkgs; [
      wget
      micro
      gh
      btop
      bottom
      feh
      # Default image viewer (common/mime.nix). Plasma pulls it in already; named here so the
      # mime defaults do not depend on the Plasma stack staying installed.
      kdePackages.gwenview
      powertop
      vlc
      pkgs.geeqie
      alejandra
      hyprmon
      fzf
      gum
      libnotify
      appimageRunWithCurl
      topgrade
      # Albert: from overlay (unstable); extensions — home/programs/albert.nix + ~/.config/albert/config.
      pkgs.albert
      # VS Code is installed by Home Manager's `programs.vscode` (home/theme/apps.nix),
      # which also registers the generated "Izar" theme extension — single owner.
      # Claude Code CLI — Conveyor member token (`claude setup-token`) and local agents.
      pkgs.claude-code
      nix-search-cli
      pkgs.xd
      libreoffice
      discord
      obsidian
      pkgs.spotify-qt
      pkgs.librespot
      pkgs.ungoogled-chromium
      bitwarden-desktop
      glow
      chafa
      brave
      pkgs.blender
      pkgs.mendeley
      astroterm
      kitty
      tree
      pkgs.fuse
      pkgs.imagemagick
      pkgs.gimp-with-plugins
      pkgs.nodejs_22
      python3
      # godot
      pkgs.godotPackages_4_7.godot
      prismlauncher
      libsForQt5.qtstyleplugin-kvantum
      qt6Packages.qtstyleplugin-kvantum
      sassc
      gnome-themes-extra
      gtk-engine-murrine
      pkgs.deluge-gtk
      pkgs.audacity
      pkgs.zip
      pkgs.ffmpeg
      pkgs.blender
    ]);

  environment = {
    shells = [pkgs.zsh];
    variables.SHELL = "${pkgs.zsh}/bin/zsh";
    sessionVariables = {
      SHELL = "${pkgs.zsh}/bin/zsh";
      # Match HM qt platform theme (kde): Dolphin/KF6 need kde, not qt5ct.
      QT_QPA_PLATFORMTHEME = "kde";
      # plasma6 installs only `plasma-applications.menu`; there is no plain `applications.menu`.
      # Plasma exports this prefix itself, Hyprland does not, and without it kbuildsycoca6
      # resolves no menu at all — leaving KDE's "Open With" application tree empty.
      XDG_MENU_PREFIX = "plasma-";
    };
  };
}
