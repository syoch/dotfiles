{ config, lib, pkgs, inputs, ... }:

let
  cfg = config.services.portal-device-agent;
  agentPkg = inputs.syoch-infra.packages.${pkgs.stdenv.hostPlatform.system}.portal-device-agent;

  agentConfig = {
    device_id = cfg.deviceId;
    display_name = cfg.displayName;
    server_url = cfg.serverUrl;
    bootstrap_token_file = cfg.bootstrapTokenFile;
    credentials_file = "${cfg.stateDirectory}/credentials.json";
    operations = cfg.extraOperations;
  };

  configFile = pkgs.writeText "portal-device-agent.json" (builtins.toJSON agentConfig);
in
{
  options.services.portal-device-agent = {
    enable = lib.mkEnableOption "the portal device agent (generic operations for this device)";

    deviceId = lib.mkOption {
      type = lib.types.str;
      default = "portal-device";
      description = "Control-plane device id.";
    };

    displayName = lib.mkOption {
      type = lib.types.str;
      default = "Portal Device Agent";
    };

    serverUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://portal.syoch.org";
      description = "Portal base URL reachable without Cloudflare Access (VPN / tailnet).";
    };

    bootstrapTokenFile = lib.mkOption {
      type = lib.types.path;
      description = "File with the one-time bootstrap token (from sops).";
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "syoch";
    };

    stateDirectory = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/portal-device-agent";
    };

    extraOperations = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [ ];
      description = "Additional device-agent operations (same schema as the agent config).";
    };

    extraPath = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Extra packages appended to the service PATH (for operation commands).";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.portal-device-agent = {
      description = "Portal device agent (${cfg.deviceId}: configured operations)";
      after = [ "network-online.target" "sops-nix.service" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];

      path = [ agentPkg pkgs.bash pkgs.coreutils ] ++ cfg.extraPath;

      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        StateDirectory = "portal-device-agent";
        StateDirectoryMode = "0700";

        ExecStart = "${agentPkg}/bin/portal-device-agent --config ${configFile}";
        Restart = "always";
        RestartSec = 5;

        Environment = [
          "XDG_RUNTIME_DIR=/run/user/1000"
        ];

        NoNewPrivileges = true;
        ProtectSystem = "strict";
        PrivateTmp = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        UMask = "0077";
      };
    };
  };
}
