{
  pkgs,
  lib,
  config,
  ...
}:
let
  # Advertise 1280x720p60 (74.25 MHz) within the two-lane CSI bandwidth.
  # The bridge needs an EDID before it asserts HDMI hotplug.
  edid = pkgs.writeText "pikvm-720p.hex" ''
    00 ff ff ff ff ff ff 00 41 2b 01 00 01 00 00 00
    01 22 01 03 80 00 00 78 06 ee 91 a3 54 4c 99 26
    0f 50 54 00 00 00 01 01 01 01 01 01 01 01 01 01
    01 01 01 01 01 01 01 1d 00 72 51 d0 1e 20 6e 28
    55 00 00 00 00 00 00 1e 00 00 00 fc 00 50 69 4b
    56 4d 20 37 32 30 70 0a 20 20 00 00 00 10 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 10
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 01
  '';
  standalone = !(config.systemd.services ? kvmd || config.systemd.services ? kvmd-otg);
  hid = pkgs.writeShellScript "pikvm-hid" (builtins.readFile ./hid.sh);
in
{
  services.udev.extraRules = lib.optionalString standalone ''
    ACTION=="add", SUBSYSTEM=="video4linux", KERNEL=="v4l-subdev*", ATTR{name}=="tc358743*", RUN+="${pkgs.v4l-utils}/bin/v4l2-ctl -d $devnode --set-edid=file=${edid},format=hex"
  '';

  hardware.deviceTree.overlays = [
    {
      name = "pikvm-capture";
      filter = "bcm2711-rpi-4-b.dtb";
      dtsFile = ./capture.dts;
    }
  ];

  boot.kernelModules = [
    "dwc2"
    "libcomposite"
    "usb_f_hid"
    "tc358743"
    "bcm2835_unicam"
  ];

  # kvmd-otg must have exclusive ownership when installed.
  systemd.services.pikvm-hid = {
    description = "Pi 4 USB-C boot keyboard and mouse";
    enable = standalone;
    wantedBy = [ "multi-user.target" ];
    requires = [ "sys-kernel-config.mount" ];
    after = [
      "sys-kernel-config.mount"
      "systemd-modules-load.service"
    ];
    conflicts = [
      "kvmd.service"
      "kvmd-otg.service"
    ];
    before = [
      "kvmd.service"
      "kvmd-otg.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${hid} start";
      ExecStopPost = "${hid} stop";
    };
  };

  environment.systemPackages = with pkgs; [
    v4l-utils
    usbutils
    (writeShellScriptBin "pikvm-diagnose" ''
      systemctl --no-pager status pikvm-hid.service
      for udc in /sys/class/udc/*; do
        [ -e "$udc" ] || { echo "No USB device controller"; break; }
        echo "$udc: $(cat "$udc/state") ($(cat "$udc/current_speed"))"
      done
      ls -l /dev/hidg* /dev/video* /dev/v4l-subdev* /dev/media*
      v4l2-ctl --list-devices
      for media in /dev/media*; do
        [ -e "$media" ] && media-ctl -d "$media" -p
      done
      for node in /sys/class/video4linux/v4l-subdev*; do
        [ -e "$node" ] || continue
        case "$(cat "$node/name")" in
          tc358743*) v4l2-ctl -d "/dev/$(basename "$node")" --query-dv-timings ;;
        esac
      done
    '')
  ];
}
