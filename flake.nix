{
  description = "Shhhcreen — per-display menu bar switches for Apple silicon Macs";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};
      inherit (pkgs) lib;

      shhhcreen = pkgs.stdenvNoCC.mkDerivation {
        pname = "shhhcreen";
        version = "1.0";

        src = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./Shhhcreen.swift
            ./Assets/Shhhcreen.icns
            ./Info.plist
            ./build.sh
          ];
        };

        # Use the host's selected Xcode toolchain for SwiftUI and code signing.
        __noChroot = true;
        buildPhase = ''
          runHook preBuild
          export HOME="$TMPDIR/home"
          export CFFIXED_USER_HOME="$HOME"
          mkdir -p "$HOME"
          export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
          export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
          bash build.sh --headless
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          mkdir -p "$out/Applications" "$out/bin"
          cp -R build/Shhhcreen.app "$out/Applications/"
          cat > "$out/bin/shhhcreen" <<EOF
          #!${pkgs.runtimeShell}
          exec /usr/bin/open "$out/Applications/Shhhcreen.app"
          EOF
          chmod +x "$out/bin/shhhcreen"
          runHook postInstall
        '';

        # Stripping or patching the bundle invalidates its ad-hoc signature.
        dontFixup = true;
        meta = {
          description = "Switch individual Mac displays on and off without unplugging them";
          mainProgram = "shhhcreen";
          platforms = [ system ];
        };
      };
    in
    {
      packages.${system} = {
        inherit shhhcreen;
        default = shhhcreen;
      };
      checks.${system}.default = shhhcreen;
      formatter.${system} = pkgs.nixfmt;
    };
}
