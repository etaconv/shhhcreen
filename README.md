# Shhhcreen

<img src="Assets/screenshot.png" width="322" alt="Shhhcreen">

## nix-darwin

Add Shhhcreen to the `inputs` block in your existing `flake.nix`:

```nix
shhhcreen.url = "github:etaconv/shhhscreen";
shhhcreen.inputs.nixpkgs.follows = "nixpkgs";
```

```nix
outputs = { self, nix-darwin, shhhcreen, ... }: {
  darwinConfigurations.host = nix-darwin.lib.darwinSystem {
    modules = [
      ./configuration.nix
      {
        environment.systemPackages = [
          shhhcreen.packages.aarch64-darwin.default
        ];
      }
    ];
  };
};
```

To update, run `nix flake update shhhcreen` in the same directory, rebuild, and restart the app.
