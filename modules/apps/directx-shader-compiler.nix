/*
  Package: directx-shader-compiler
  Description: Microsoft DirectX Shader Compiler (dxc) compiling HLSL to DXIL or SPIR-V.
  Homepage: https://github.com/microsoft/DirectXShaderCompiler
  Documentation: https://github.com/microsoft/DirectXShaderCompiler/wiki
  Repository: https://github.com/microsoft/DirectXShaderCompiler

  Summary:
    * Compiles HLSL shaders for Direct3D 12 and, with -spirv, for Vulkan.
    * Provides the dxc command.

  Options:
    -T <profile>: Set the target shader profile, for example `ps_6_0`.
    -E <name>: Set the entry point function.
    -spirv: Emit SPIR-V instead of DXIL.
*/
{
  flake.nixosModules.apps.directx-shader-compiler =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.directx-shader-compiler.extended;
    in
    {
      options.programs.directx-shader-compiler.extended = {
        enable = lib.mkEnableOption "directx-shader-compiler";
        package = lib.mkPackageOption pkgs "directx-shader-compiler" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
