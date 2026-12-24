# Daily inclement-weather heads-up to the Hearthchime Discord webhook.
# The script is ./weather-alert.py: Open-Meteo forecast + AQI, one post or
# silence, each condition with the hours it is expected. Fail-open like
# hearth-notify — never print the webhook URL. Config lives in
# intranet/config/alerts/ (not a browser widget).
{
  lib,
  pkgs,
  ...
}: let
  checkout = let
    env = builtins.getEnv "NIXOS_DIR";
    home = builtins.getEnv "HOME";
  in
    if env != ""
    then env
    else if home != ""
    then "${home}/.config/nixos"
    else "";

  local = "${checkout}/hosts/Hearth/intranet/config/alerts/config.nix";
  example = ./intranet/config/alerts/config.example.nix;
  loaded =
    if checkout != "" && builtins.pathExists (/. + local)
    then import (/. + local)
    else import example;

  defaults = {
    enable = true;
    time = "07:00";
    place = "Kirkland";
    latitude = 47.6774;
    longitude = -122.1982;
    linkUrl = null;
    thresholds = {
      windGustMph = 30;
      highTempF = 90;
      lowTempF = 25;
      precipProbabilityPct = 60;
      snowfallIn = 0.1;
      usAqi = 100;
    };
  };

  cfg =
    defaults
    // loaded
    // {
      thresholds = defaults.thresholds // (loaded.thresholds or {});
    };

  settings = pkgs.writeText "hearth-weather-alert.json" (builtins.toJSON {
    place = cfg.place;
    latitude = cfg.latitude;
    longitude = cfg.longitude;
    linkUrl = cfg.linkUrl;
    thresholds = cfg.thresholds;
  });

  writer = pkgs.writeShellApplication {
    name = "hearth-weather-alert";
    runtimeInputs = [pkgs.coreutils pkgs.python3];
    text = ''
      set -euo pipefail
      export HEARTH_WEATHER_ALERT_SETTINGS="${settings}"
      python3 ${./weather-alert.py}
    '';
  };
in
  lib.mkIf (cfg.enable or true) {
    systemd.services.hearth-weather-alert = {
      description = "Daily Hearthchime inclement-weather heads-up";
      after = ["network-online.target"];
      wants = ["network-online.target"];
      serviceConfig = {
        Type = "oneshot";
        User = "wiz";
        Group = "users";
        ExecStart = "${writer}/bin/hearth-weather-alert";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        TimeoutStartSec = "60s";
      };
    };

    systemd.timers.hearth-weather-alert = {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnCalendar = "*-*-* ${cfg.time}:00 America/Los_Angeles";
        Persistent = true;
        AccuracySec = "1min";
        Unit = "hearth-weather-alert.service";
      };
    };
  }
