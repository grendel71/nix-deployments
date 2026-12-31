# The PiKVM daemon. Paths that upstream hardcodes to /usr are set in the
# generated configuration (see ../kvmd.nix) instead of being patched here.
{
  lib,
  python314Packages,
  fetchFromGitHub,
  libxkbcommon,
  ustreamer,
}:
python314Packages.buildPythonApplication (finalAttrs: {
  pname = "kvmd";
  version = "4.250";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "pikvm";
    repo = "kvmd";
    tag = "v${finalAttrs.version}";
    hash = "sha256-TdO4cDFmf48RLshzQTYeRHiwY0k2g8rM5zWLLVPu/VA=";
  };

  patches = [
    # Mainline kernels lack some of the PiKVM kernel's gadget attributes.
    ./kvmd-mainline-gadget.patch
    # Release held keys before a switch, and show refusals in the UI.
    ./kvmd-release-on-switch.patch
    # Give the menus the real navbar height, see mobile.css.
    ./kvmd-navbar-height.patch
  ];

  postPatch = ''
    cp ${./mtviki.py} kvmd/plugins/ugpio/mtviki.py
    # Upstream's pages have no viewport, so phones lay them out 980px wide.
    for page in web/{,login/,kvm/,ipmi/,vnc/}index.html; do
      substituteInPlace $page --replace-fail '<meta charset="utf-8">' \
        '<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">'
    done
    cat ${./mobile.css} >> web/share/css/x-mobile.css

    # Some tools parse their arguments twice and validate this default even when
    # --main-config is given, so the default has to exist.
    substituteInPlace kvmd/apps/__init__.py \
      --replace-fail /usr/lib/kvmd/main.yaml /etc/kvmd/main.yaml
    # find_library needs a compiler or ldconfig, which are missing at runtime.
    substituteInPlace kvmd/libc.py \
      --replace-fail 'ctypes.util.find_library("c")' '"libc.so.6"'
    substituteInPlace kvmd/keyboard/printer.py \
      --replace-fail 'ctypes.util.find_library("xkbcommon")' '"${lib.getLib libxkbcommon}/lib/libxkbcommon.so.0"'
  '';

  build-system = [ python314Packages.setuptools ];

  # Only what the services in ../kvmd.nix import. VNC, IPMI, OLED, LDAP, RADIUS
  # and Bluetooth need more.
  dependencies = with python314Packages; [
    aiofiles
    aiohttp
    async-lru
    bcrypt
    dbus-next
    evdev
    gpiod
    mako
    netifaces
    passlib
    pillow
    psutil
    pygments
    pyotp
    pyserial
    pyudev
    pyusb
    qrcode
    ruamel-yaml
    setproctitle
    six
    spidev
    systemd-python
    (toPythonModule ustreamer)
    xlib
    zstandard
  ];

  nativeCheckInputs = [ python314Packages.pytestCheckHook ];
  enabledTestPaths = [ "${../tests}" ];
  pytestFlags = [ "-pno:cacheprovider" ];
  pythonImportsCheck = [
    "kvmd.apps.kvmd"
    "kvmd.apps.kvmd.server"
    "kvmd.apps.otg"
    "kvmd.apps.pst.server"
    "kvmd.apps.htpasswd"
    "kvmd.plugins.hid.otg"
    "kvmd.plugins.msd.otg"
  ];

  postInstall = ''
    mkdir -p $out/share/kvmd/extras
    cp -r web contrib/keymaps $out/share/kvmd/
    cp -r configs $out/share/kvmd/configs.default
    find $out/share/kvmd/web -name '*.pug' -delete
    # Default credentials must not be usable by accident.
    rm $out/share/kvmd/configs.default/kvmd/{*passwd,totp.secret}
  '';

  meta = {
    description = "Main PiKVM daemon";
    homepage = "https://github.com/pikvm/kvmd";
    license = lib.licenses.gpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "kvmd";
  };
})
