# nixpkgs has 6.56. Capture through a separate bridge subdevice
# (--media-device) and the kvmd 4.250 interface need 6.67.
{
  ustreamer,
  fetchFromGitHub,
  python314Packages,
}:
(ustreamer.override {
  withJanus = false;
  python3Packages = python314Packages; # kvmd imports the memsink module
}).overrideAttrs
  (old: {
    version = "6.67";
    src = fetchFromGitHub {
      owner = "pikvm";
      repo = "ustreamer";
      tag = "v6.67";
      hash = "sha256-fIjvxgFiwpPJ2M8v5AxeRnm+7kofXozD5dEe6pIjczk=";
    };
    nativeBuildInputs = old.nativeBuildInputs ++ [ python314Packages.installer ];
  })
