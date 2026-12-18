{
    config,
    lib,
    pkgs,
    ...
}:
{
    nixpkgs.config.allowUnfree = true;
    hardware.graphics.enable = true;
    services.xserver.videoDrivers = [ "nvidia" ];

    hardware.nvidia = {
        open = false;
        modesetting.enable = true;
        nvidiaPersistenced = true;
        package = config.boot.kernelPackages.nvidiaPackages.legacy_580;
    }; 
    
}