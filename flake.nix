{
  description = "Verilog/SystemVerilog project";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
      forAllSystems = f:
        nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # Outside NixOS, Nix programs can't find the system's graphics drivers,
      # so point Surfer at Mesa from nixpkgs (AMD and Intel GPUs).
      surferFor = pkgs:
        if pkgs.stdenv.hostPlatform.isLinux then
          pkgs.writeShellScriptBin "surfer" ''
            if [ ! -e /run/opengl-driver ]; then
              export LIBGL_DRIVERS_PATH=${pkgs.mesa}/lib/dri
              export GBM_BACKENDS_PATH=${pkgs.mesa}/lib/gbm
              export __EGL_VENDOR_LIBRARY_FILENAMES=${pkgs.mesa}/share/glvnd/egl_vendor.d/50_mesa.json
            fi
            exec ${pkgs.surfer}/bin/surfer "$@"
          ''
        else
          pkgs.surfer;
    in
    {
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.verilator # lint and simulation
            pkgs.verible # style lint, formatter, language server
            pkgs.slang-server # language server: cross-file navigation, completion
            (surferFor pkgs) # waveform viewer
            pkgs.sby # formal verification (SymbiYosys)
            pkgs.yosys # synthesis, and sby's front end
            pkgs.yices # solver used by sby
            pkgs.gnumake
            pkgs.python3 # used by Verilator's build

            pkgs.iverilog # used by the Tiny Tapeout cocotb tests
            pkgs.llvmPackages.clang-unwrapped # RISC-V compiler for sw/
            pkgs.lld
            pkgs.openvaf # transistor models for ngspice
            pkgs.llvm
            pkgs.uv # python tools (cocotb, LibreLane)
          ];
        };
      });
    };
}
