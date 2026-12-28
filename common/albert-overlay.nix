# Albert 34+ from nixos-unstable (bundled Firefox Python plugin).
# Used by profiles/workstation.nix and profiles/media-desktop.nix.
{unstablePkgs, ...}: {
  nixpkgs.overlays = [
    (final: prev: {
      # shortcut: 35.2.0 misses `#include <QFileInfo>` and fails against newer Qt;
      # drop the postPatch once unstable ships a release that builds.
      albert = unstablePkgs.albert.overrideAttrs (old: {
        postPatch =
          (old.postPatch or "")
          + ''
            sed -i '1i #include <QFileInfo>' src/icon/filetypeicon.cpp
          '';
      });
    })
  ];
}
