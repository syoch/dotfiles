{ pkgs, config, ... }:
{
  sops.secrets."nextcloud-admin-password" = {
    owner = "root";
    path = "/etc/nixos/nextcloud-admin-password";
  };
  sops.secrets."nextcloud-whiteboard" = {
    owner = "root";
    path = "/etc/nixos/nextcloud-whiteboard";
  };
  sops.secrets."nextcloud-env" = {
    owner = "root";
    path = "/etc/nixos/nextcloud-env";
  };

  environment.systemPackages = [
    pkgs.imagemagick
  ];

  services.nextcloud = {
    enable = true;

    hostName = config.servers.hosts."nextcloud".fqdn;
    database.createLocally = true;
    config.dbtype = "pgsql";
    settings.datadirectory = "/srv/NAS/nextcloud";
    maxUploadSize = "16G";
    phpExtraExtensions = all: [
      all.pdlib
      all.bz2
      all.smbclient
      all.imagick
    ];
    phpOptions."max_execution_time" = "7200";
    phpOptions."max_input_time" = "7200";
    phpOptions."opcache.interned_strings_buffer" = "32";
    fastcgiTimeout = 3600;

    package = pkgs.nextcloud35;
    extraApps = {
      inherit (pkgs.nextcloud35Packages.apps) calendar tasks whiteboard;
      inherit (pkgs.nextcloud35Packages.apps) deck;
      inherit (pkgs.nextcloud35Packages.apps) spreed;
      ncgantt = pkgs.fetchNextcloudApp {
        url = "https://github.com/xenofex7/nextcloud-gantt/archive/9d186488518a8072837e9ab4318088335a8266b7.tar.gz";
        hash = "sha256-gozACkVIIyEqoOvT7jn1PwTDbTUDhje/Wf1wd0fRLMs=";
        license = "agpl3Only";
        patches = [
          ./ncgantt.patch
        ];
      };
    };

    config.adminpassFile = config.sops.secrets."nextcloud-admin-password".path;
    settings.trusted_domains = [
      config.servers.hosts."nextcloud".fqdn
    ];
    settings.maintenance_window_start = 18;
    settings.overwriteprotocol = "https";
    # 動画サムネイル (OC\Preview\Movie) を有効化。ffmpeg は PATH 経由でも見つかるが明示指定する。
    settings.ffmpeg = "/run/current-system/sw/bin/ffmpeg";
    settings.enabledPreviewProviders = [
      "OC\\Preview\\PNG"
      "OC\\Preview\\JPEG"
      "OC\\Preview\\GIF"
      "OC\\Preview\\BMP"
      "OC\\Preview\\XBitmap"
      "OC\\Preview\\Krita"
      "OC\\Preview\\WebP"
      "OC\\Preview\\MarkDown"
      "OC\\Preview\\TXT"
      "OC\\Preview\\OpenDocument"
      "OC\\Preview\\PDF"
      "OC\\Preview\\Movie"
    ];
    https = true;
  };

  servers.hosts."nextcloud".ssl = "dns-01";

  systemd.services.nextcloud-custom-config = {
    path = [ config.services.nextcloud.occ ];
    script = ''
      source ${config.sops.secrets."nextcloud-env".path}

      function nextcloud-occ {
        /run/current-system/sw/bin/nextcloud-occ "$@"
      }

      nextcloud-occ app:enable user_ldap
      nextcloud-occ app:enable admin_audit
      nextcloud-occ app:enable deck
      nextcloud-occ app:enable previewgenerator
      nextcloud-occ app:enable calendar
      nextcloud-occ app:enable tasks
      nextcloud-occ app:enable whiteboard
      nextcloud-occ app:enable files_external
      nextcloud-occ app:enable spreed
      nextcloud-occ config:app:set whiteboard collabBackendUrl --value="https://${
        config.servers.hosts."nextcloud".fqdn
      }/whiteboard/"
      nextcloud-occ config:app:set whiteboard jwt_secret_key --value="$NEXTCLOUD_WHITEBOARD_JWT_SECRET_KEY"

    '';
    after = [ "nextcloud-setup.service" ];
    wantedBy = [ "multi-user.target" ];
  };

  services.nginx.virtualHosts."${config.servers.hosts."nextcloud".fqdn}" = {
    extraConfig = ''
      client_body_buffer_size 1m;
      # Large file transfer support - timeouts for uploads
      client_body_timeout 3600s;
      send_timeout 3600s;
      keepalive_timeout 3600s;
      proxy_connect_timeout 3600s;
      proxy_send_timeout 3600s;
      proxy_read_timeout 3600s;

    '';
    locations."/whiteboard/" = {
      proxyPass = "http://localhost:3002/";
      proxyWebsockets = true;
    };
  };

  services.nextcloud-whiteboard-server = {
    enable = true;
    settings.NEXTCLOUD_URL = "http://${config.servers.hosts."nextcloud".fqdn}";
    secrets = [ config.sops.secrets."nextcloud-whiteboard".path ];
  };
}
