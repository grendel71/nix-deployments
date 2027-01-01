# PiKVM web console, user "admin": https://10.0.0.147 (rack Wi-Fi) or
# https://192.168.1.165 (Ethernet, address from DHCP).
# Password: sops -d --extract '["kvmd-admin-password"]' secrets/pikvm.yaml
#
# GPIO 23 and 24 belong to the MT-VIKI switch. kvmd's own ATX defaults would
# drive GPIO 23 as an output, so ATX has to stay disabled on this wiring.
{
  pkgs,
  lib,
  config,
  ...
}:
let
  # Names shown next to the port buttons. Only add hosts that were verified.
  hosts = {
    "1" = "pve dell";
    "2" = "truenas";
    "3" = "router";
    "4" = "pve3";
    "5" = "workstation";
  };
  ports = map toString (lib.range 1 8);

  ustreamer = pkgs.callPackage ./pkgs/ustreamer.nix { };
  kvmd = pkgs.callPackage ./pkgs/kvmd.nix { inherit ustreamer; };
  touch = pkgs.callPackage ./pkgs/touch.nix { };
  share = "${kvmd}/share/kvmd";

  msdDir = "/var/lib/kvmd/msd";
  pstDir = "/var/lib/kvmd/pst";
  tlsDir = "/var/lib/kvmd-tls";
  altNames = "DNS:pikvm,IP:10.0.0.147,IP:192.168.1.165";
  noop = [ "${pkgs.coreutils}/bin/true" ];

  # The I2C bus number in the bridge's name changes between boots.
  streamer = pkgs.writeShellScript "pikvm-streamer" ''
    for name in /sys/class/video4linux/v4l-subdev*/name; do
      [[ -e $name ]] || continue
      read -r entity < "$name"
      if [[ $entity == tc358743* ]]; then
        exec ${ustreamer}/bin/ustreamer --media-entity-name="$entity" "$@"
      fi
    done
    echo "The TC358743 HDMI bridge was not found" >&2
    exit 1
  '';

  # Mainline has no /dev/vcio. Report the under-voltage alarm that it does have
  # in the format of "vcgencmd get_throttled".
  throttled = pkgs.writeShellScript "pikvm-throttled" ''
    for name in /sys/class/hwmon/hwmon*/name; do
      if [[ $(< "$name") == rpi_volt ]]; then
        echo "throttled=0x$(< "''${name%name}in0_lcrit_alarm")"
        exit 0
      fi
    done
    exit 1
  '';

  settings = {
    kvmd = {
      auth = {
        internal = {
          type = "htpasswd";
          file = config.sops.secrets.kvmd-htpasswd.path;
        };
        totp.secret.file = "";
      };
      info = {
        meta = "${pkgs.writeText "kvmd-meta.yaml" (builtins.toJSON { server.host = config.networking.hostName; })}";
        extras = "${share}/extras";
        hw = {
          platform = "${pkgs.writeText "kvmd-platform" ''
            PIKVM_MODEL=v2
            PIKVM_VIDEO=hdmi
            PIKVM_BOARD=rpi4
          ''}";
          vcgencmd_cmd = [ "${throttled}" ];
        };
      };
      hid = {
        type = "otg";
        keymap = "${share}/keymaps/en-us";
      };
      atx.type = "disabled";
      msd = {
        type = "otg";
        remount_cmd = noop;
      };
      streamer = {
        pre_start_cmd = noop;
        post_stop_cmd = noop;
        desired_fps.default = 30;
        # No hardware encoder on the mainline kernel, so MJPEG on the CPU.
        cmd = [
          "${streamer}"
          "--device=/dev/kvmd-video"
          "--media-device=/dev/kvmd-video-media"
          "--persistent"
          "--dv-timings"
          "--format=uyvy"
          "--buffers=6"
          "--encoder=cpu"
          "--workers=3"
          "--quality={quality}"
          "--desired-fps={desired_fps}"
          "--drop-same-frames=30"
          "--unix={unix}"
          "--unix-rm"
          "--unix-mode=0660"
          "--exit-on-parent-death"
          "--process-name-prefix={process_name_prefix}"
          "--notify-parent"
          "--no-log-colors"
        ];
      };
      switch.default_edid = "${share}/configs.default/kvmd/edid/v2.hex";
      gpio = {
        drivers.mtviki.type = "mtviki";
        scheme = lib.mergeAttrsList (
          map (port: {
            "port${port}_led" = {
              driver = "mtviki";
              pin = port;
              mode = "input";
            };
            "port${port}" = {
              driver = "mtviki";
              pin = port;
              mode = "output";
              switch = false;
            };
          }) ports
        );
        view = {
          header.title = "Switch";
          table = map (port: [
            "#${port}${lib.optionalString (hosts ? ${port}) " ${hosts.${port}}"}"
            "port${port}_led"
            "port${port}|confirm|Select"
          ]) ports;
        };
      };
    };
    pst.remount_cmd = noop;
    otg.udc = "fe980000.usb";
  };

  main = pkgs.writeText "kvmd-main.yaml" (builtins.toJSON settings);
  overrides = pkgs.runCommand "kvmd-overrides" { } ''
    mkdir -p $out/override.d
    touch $out/override.yaml
  '';
  flags = "--main-config=${main} --override-dir=${overrides}/override.d --override-config=${overrides}/override.yaml";

  nginxConfig = pkgs.runCommand "kvmd-nginx" { } ''
    cp -r ${share}/configs.default/nginx $out
    chmod -R u+w $out
    substituteInPlace $out/*.conf \
      --replace-quiet /etc/kvmd/nginx $out \
      --replace-quiet /etc/kvmd/web.css ${share}/configs.default/kvmd/web.css \
      --replace-quiet /usr/share/kvmd ${share}
  '';
in
{
  # An invalid configuration fails the build, not the running console.
  system.checks = [
    (pkgs.runCommand "kvmd-config-check" { } ''
      ${kvmd}/bin/kvmd ${flags} --dump-config > $out
    '')
  ];

  sops.secrets.kvmd-htpasswd = {
    sopsFile = ../secrets/pikvm.yaml;
    owner = "kvmd";
    restartUnits = [ "kvmd.service" ];
  };

  users.groups = {
    kvmd = { };
    kvmd-pst = { };
    # Looked up by kvmd at startup. Members could use the API without a login.
    kvmd-selfauth = { };
  };
  users.users = {
    kvmd = {
      isSystemUser = true;
      group = "kvmd";
      extraGroups = [
        "kvmd-pst"
        "video"
        "systemd-journal"
      ];
    };
    kvmd-pst = {
      isSystemUser = true;
      group = "kvmd-pst";
      extraGroups = [ "kvmd" ];
    };
    nginx.extraGroups = [ "kvmd" ];
  };

  environment.etc = {
    "kvmd/main.yaml".source = main;
    "kvmd/override.yaml".source = "${overrides}/override.yaml";
    "kvmd/override.d".source = "${overrides}/override.d";

    # kvmd finds its storage through fstab markers. It gets its own file, so that
    # no real mount (and no boot) depends on it.
    "kvmd/fstab".text = ''
      none ${msdDir} none X-kvmd.otgmsd-root=${msdDir},X-kvmd.otgmsd-user=kvmd 0 0
      none ${pstDir} none X-kvmd.pst-root=${pstDir},X-kvmd.pst-user=kvmd-pst 0 0
    '';
  };

  systemd.tmpfiles.rules = [
    "d /run/kvmd 0775 kvmd kvmd -"
    "d /var/lib/kvmd 0755 root root -"
    "d ${msdDir} 0755 kvmd kvmd -"
    "d ${pstDir} 1775 kvmd-pst kvmd-pst -"
  ];

  services.udev.extraRules = ''
    KERNEL=="video[0-9]*", SUBSYSTEM=="video4linux", KERNELS=="fe801000.csi", ATTR{name}=="unicam-image", GROUP="kvmd", SYMLINK+="kvmd-video", TAG+="systemd"
    KERNEL=="media[0-9]*", SUBSYSTEM=="media", KERNELS=="fe801000.csi", GROUP="kvmd", SYMLINK+="kvmd-video-media"
    KERNEL=="hidg0", GROUP="kvmd", MODE="0660", SYMLINK+="kvmd-hid-keyboard"
    KERNEL=="hidg1", GROUP="kvmd", MODE="0660", SYMLINK+="kvmd-hid-mouse"
    KERNEL=="hidg2", GROUP="kvmd", MODE="0660", SYMLINK+="kvmd-hid-mouse-alt"
    KERNEL=="gpiochip0", SUBSYSTEM=="gpio", GROUP="kvmd", MODE="0660", SYMLINK+="kvmd-gpio"
  '';
  boot.kernelModules = [ "usb_f_mass_storage" ];

  systemd.services = {
    kvmd-otg = {
      restartTriggers = [ main ];
      description = "PiKVM - USB gadget";
      wantedBy = [ "multi-user.target" ];
      requires = [ "sys-kernel-config.mount" ];
      after = [
        "sys-kernel-config.mount"
        "systemd-modules-load.service"
        "systemd-tmpfiles-setup.service"
      ];
      before = [ "kvmd.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${kvmd}/bin/kvmd-otg start";
        ExecStop = "${kvmd}/bin/kvmd-otg stop";
      };
    };

    kvmd-pst = {
      restartTriggers = [ main ];
      description = "PiKVM - Persistent storage";
      wantedBy = [ "multi-user.target" ];
      before = [ "kvmd.service" ];
      serviceConfig = {
        User = "kvmd-pst";
        Group = "kvmd-pst";
        ExecStart = "${kvmd}/bin/kvmd-pst --run";
        Restart = "always";
        RestartSec = 3;
        TimeoutStopSec = 5;
      };
    };

    kvmd = {
      restartTriggers = [ main ];
      description = "PiKVM - Main daemon";
      wantedBy = [ "multi-user.target" ];
      # Restart together with the gadget: kvmd keeps its device files open.
      requires = [ "kvmd-otg.service" ];
      after = [
        "kvmd-otg.service"
        "network.target"
      ];
      serviceConfig = {
        User = "kvmd";
        Group = "kvmd";
        ExecStart = "${kvmd}/bin/kvmd --run";
        Restart = "always";
        RestartSec = 3;
        TimeoutStopSec = 10;
        KillMode = "mixed";
      };
    };

    kvmd-tls = {
      description = "PiKVM - Self-signed certificate";
      requiredBy = [ "nginx.service" ];
      before = [ "nginx.service" ];
      path = [ pkgs.openssl ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StateDirectory = "kvmd-tls";
        UMask = "0077";
      };
      script = ''
        cd ${tlsDir}
        if [[ ! -s server.key || $(cat names 2>/dev/null) != "${altNames}" ]] \
          || ! openssl x509 -in server.crt -noout -checkend 2592000; then
          openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
            -days 825 -subj "/CN=pikvm" \
            -addext "subjectAltName=${altNames}" \
            -keyout server.key -out server.crt
          echo "${altNames}" > names
        fi
        chown root:nginx . server.key server.crt
        chmod 0750 .
        chmod 0640 server.key server.crt
      '';
    };
  };

  services.nginx = {
    enable = true;
    appendHttpConfig = ''
      include ${nginxConfig}/kvmd.ctx-http.conf;
      map $http_user_agent $pikvm_phone {
        default 0;
        "~iPhone|iPod|Android.*Mobile" 1;
      }
    '';
    virtualHosts.pikvm = {
      default = true;
      # wlan0 has a public IPv6 address. Stay behind the router's NAT.
      listenAddresses = [ "0.0.0.0" ];
      forceSSL = true;
      http2 = false; # The UI uses websockets
      sslCertificate = "${tlsDir}/server.crt";
      sslCertificateKey = "${tlsDir}/server.key";
      extraConfig = ''
        client_max_body_size 4k;
        include ${nginxConfig}/kvmd.ctx-server.conf;
      '';
      # Phone console. Only static files, with its own login form. Everything
      # it does goes through the API, which checks the login.
      locations."= /m".return = "302 /m/";
      # Phones start there. /kvm/ stays reachable for "Open the full console".
      locations."= /" = {
        root = "${share}/web";
        extraConfig = ''
          if ($pikvm_phone) {
            return 302 /m/;
          }
          include ${nginxConfig}/loc-login.conf;
          include ${nginxConfig}/loc-nocache.conf;
        '';
      };
      locations."/m/" = {
        alias = "${touch}/";
        extraConfig = ''
          auth_request off;
          include ${nginxConfig}/loc-nocache.conf;
          add_header Content-Security-Policy "default-src 'self'; connect-src 'self' wss://$host; frame-ancestors 'none'; base-uri 'none'";
          add_header X-Content-Type-Options nosniff;
        '';
      };
    };
  };

  # Rack Wi-Fi and Ethernet, not other interfaces.
  networking.firewall.interfaces = lib.genAttrs [ "wlan0" "end0" ] (_: {
    allowedTCPPorts = [
      80
      443
    ];
  });
}
