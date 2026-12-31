# The phone console served at /m/ (static files)
{ lib, buildNpmPackage }:
buildNpmPackage {
  pname = "pikvm-touch";
  version = "1.0.0";
  src = lib.fileset.toSource {
    root = ../touch;
    fileset = lib.fileset.unions [
      ../touch/package.json
      ../touch/package-lock.json
      ../touch/build.mjs
      ../touch/src
      ../touch/test
    ];
  };
  npmDepsHash = "sha256-+STKJe97uYW1/hMhUwi3kClffPgn00WpyqZ2PaP0A7w=";
  doCheck = true;
  checkPhase = "npm test";
  installPhase = "cp -r dist $out";
}
