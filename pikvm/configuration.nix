{
  pkgs,
  config,
  ...
}:
let
  locale = "en_US.UTF-8";
in
{
  imports = [
    ../common/sops.nix
    ./kvm.nix
  ];

  system.stateVersion = "23.11";

  networking.hostName = "pikvm";

  # Keep Wi-Fi credentials in NetworkManager's existing system connection.
  # Only this profile uses the rack LAN. Other WLANs must keep their own IPv4
  # settings. Update the UUID if the connection is recreated after a reflash.
  systemd.services.pikvm-wlan-ipv4 = {
    description = "Set the PiKVM management address on the rack Wi-Fi profile";
    wantedBy = [ "multi-user.target" ];
    requires = [ "NetworkManager.service" ];
    after = [
      "NetworkManager.service"
      "NetworkManager-wait-online.service"
    ];
    path = [ config.networking.networkmanager.package ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      profile=f358a503-29ae-4154-bca6-ee67808fb8bd
      nmcli connection modify uuid "$profile" \
        ipv4.method manual ipv4.addresses 10.0.0.147/24 \
        ipv4.gateway 10.0.0.1 ipv4.dns "75.75.75.75,75.75.76.76"

      # Reapply in place without dropping the Wi-Fi association during switch.
      if [ "$(nmcli -g GENERAL.CON-UUID device show wlan0)" = "$profile" ]; then
        nmcli device reapply wlan0
      fi
    '';
  };

  environment.systemPackages = with pkgs; [
    firefox
    vim
  ];

  time.timeZone = "America/New_York";

  i18n = {
    defaultLocale = locale;
    extraLocaleSettings = {
      LC_ADDRESS = locale;
      LC_IDENTIFICATION = locale;
      LC_MEASUREMENT = locale;
      LC_MONETARY = locale;
      LC_NAME = locale;
      LC_NUMERIC = locale;
      LC_PAPER = locale;
      LC_TELEPHONE = locale;
      LC_TIME = locale;
    };
  };

  services.openssh = {
    enable = true;
    openFirewall = true;
    settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = false;
    };
  };

  security.sudo.wheelNeedsPassword = false;

  # Decrypted with the host's SSH key (common/sops.nix). If the SD card is
  # reflashed, update the pikvm key in .sops.yaml and run
  # `sops updatekeys secrets/pikvm.yaml`.
  sops.secrets.blau-password-hash = {
    sopsFile = ../secrets/pikvm.yaml;
    neededForUsers = true;
  };

  users.mutableUsers = false;
  users.users.blau = {
    isNormalUser = true;
    home = "/home/blau";
    description = "blau";
    hashedPasswordFile = config.sops.secrets.blau-password-hash.path;
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIfsl37+JcWrenYNk12EMKzFWTqBQC9i2j6OlGF20W/5 blau@blau-pc"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFnx/ZGyG6ED/Pe1SUWEDeGhuAl5PV6thdet6Pu9p55z blau@blau-pc"
    ];
  };

  # Generating the NixOS manual is slow on the Pi.
  documentation.nixos.enable = false;

  services.xserver.enable = true;
  services.displayManager.gdm.enable = true;
  services.desktopManager.gnome.enable = true;

  # GNOME enables PipeWire, which conflicts with the PulseAudio daemon; PipeWire
  # serves PulseAudio clients itself.
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };
}
