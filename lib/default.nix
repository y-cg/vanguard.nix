# The GitHub workflows ask these two functions which jobs to run.
# Changed paths come from dorny/paths-filter. Version bumps come from
# passthru.updateScript via nix-update. This file only turns those into a
# matrix. It does not fetch, build, or open pull requests.
{
  self,
  lib,
}:

let
  # Labels match the hosted runners in .github/workflows/ci.yml.
  runners = [
    {
      system = "x86_64-linux";
      os = "ubuntu-latest";
    }
    {
      system = "aarch64-linux";
      os = "ubuntu-24.04-arm";
    }
    {
      system = "aarch64-darwin";
      os = "macos-latest";
    }
  ];

  # Evaluating forester runs the opam solver, which imports a derivation.
  # The package has no updateScript and CI pushes it by default, so the
  # planners skip that evaluation. A new package that imports a derivation
  # fails the plan until it is added here.
  ifdPackages = [ "forester" ];

  runnerSystems = map (runner: runner.system) runners;

  namesBySystem = lib.mapAttrs (_: builtins.attrNames) (lib.getAttrs runnerSystems self.packages);

  known = lib.unique (lib.concatLists (lib.attrValues namesBySystem));

  validName = name: builtins.match "[A-Za-z0-9._+-]+" name != null;

  splitPackages = raw: lib.filter (name: name != "") (map lib.trim (lib.splitString "," raw));

  zeroBase = base: base != "" && builtins.match "0+" base != null;

  cacheOf =
    name:
    if lib.elem name ifdPackages then
      lib.warn "ci: ${name} keeps cache push; its evaluation imports a derivation" "push"
    else
      let
        system = lib.findFirst (system: lib.elem name namesBySystem.${system}) null runnerSystems;
      in
      if system == null then
        throw "ci: ${name} is not exposed on a CI runner"
      else
        self.packages.${system}.${name}.ciCache or "push";

  namesFromFiles =
    files:
    lib.unique (
      lib.filter (name: name != null && lib.elem name known) (
        map (
          path:
          let
            matched = builtins.match "packages/([A-Za-z0-9._+-]+)/.*" path;
          in
          if matched == null then null else builtins.head matched
        ) files
      )
    );

  # Runner order, then each system's attribute order. A package is listed
  # once per system that actually exposes it.
  ciInclude =
    selected:
    let
      caches = lib.genAttrs selected cacheOf;
    in
    lib.concatMap (
      runner:
      let
        names = namesBySystem.${runner.system} or [ ];
      in
      map (package: {
        inherit package;
        inherit (runner) system os;
        cache = caches.${package};
      }) (lib.filter (package: lib.elem package selected) names)
    ) runners;

  scriptRow = package: {
    inherit package;
    mode = "script";
    args = "--use-update-script";
  };

  updateRow =
    name:
    if lib.elem name ifdPackages then
      throw "${name} cannot be classified because its evaluation imports a derivation"
    else if self.packages."x86_64-linux".${name} ? updateScript then
      scriptRow name
    else
      {
        package = name;
        mode = "unstable";
        args = "--version=unstable";
      };

in
{
  # Daily schedule: every x86_64-linux package with passthru.updateScript.
  # A named package without one is nix-update --version=unstable (jj-ryu).
  updatePlan =
    {
      package ? "",
    }:
    let
      name = lib.trim package;
      names = namesBySystem."x86_64-linux" or [ ];
      scheduled = lib.filter (
        package:
        if lib.elem package ifdPackages then
          lib.warn "update: ${package} stays off the schedule; its evaluation imports a derivation" false
        else
          self.packages."x86_64-linux".${package} ? updateScript
      ) names;
      rows =
        if name == "" then
          map scriptRow scheduled
        else if !(validName name) then
          throw "invalid package name: ${name}"
        else if !(lib.elem name names) then
          throw "unknown package: ${name}"
        else
          [ (updateRow name) ];
    in
    if rows == [ ] then throw "no packages define an updateScript" else { include = rows; };

  # event = workflow_dispatch builds exactly `packages` (comma-separated).
  # Otherwise a base of only zeros selects nothing, and `filesJson` is the
  # JSON list of changed paths from dorny/paths-filter. A path selects a
  # package only when it is packages/<name>/... and <name> is a flake package.
  ciPlan =
    {
      event ? "",
      filesJson ? "",
      packages ? "",
      base ? "",
    }:
    let
      requested = splitPackages packages;
      invalid = lib.filter (name: !validName name) requested;
      unknown = lib.sort (a: b: a < b) (lib.unique (lib.filter (name: !(lib.elem name known)) requested));
      files = if filesJson == "" || filesJson == "null" then [ ] else builtins.fromJSON filesJson;
      selected =
        if event == "workflow_dispatch" then
          if invalid != [ ] then
            throw "invalid package name: ${builtins.head invalid}"
          else if unknown != [ ] then
            throw "unknown packages: ${lib.concatStringsSep ", " unknown}"
          else
            lib.unique requested
        else if base == "" || zeroBase base then
          [ ]
        else
          namesFromFiles files;
    in
    {
      include = ciInclude selected;
    };
}
