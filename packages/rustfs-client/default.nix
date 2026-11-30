{
  lib,
  rustPlatform,
  fetchFromGitHub,
  nix-update-script,
  installShellFiles,
}:

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "rustfs-client";
  version = "0.1.39";
  __structuredAttrs = true;

  src = fetchFromGitHub {
    owner = "rustfs";
    repo = "cli";
    tag = "v${finalAttrs.version}";
    hash = "sha256-mCuhQcoRxEbIWXM3oXBwtuFF+ZTFGX1yULbVgHMXu/A=";
  };

  cargoHash = "sha256-EAu73ThGyW/nh7WHPvNtS/b72OYFRmwfiU0DMRp3Wcg=";

  # Upstream MSRV is ahead of nixpkgs rustc; the crate still builds on our toolchain.
  postPatch = ''
    find . -name Cargo.toml -print0 | xargs -0 sed -i 's/rust-version = "1.99.0"/rust-version = "1.95.0"/g'
  '';

  nativeBuildInputs = [ installShellFiles ];

  postInstall = ''
    installShellCompletion --cmd rc \
      --bash <($out/bin/rc completions bash) \
      --fish <($out/bin/rc completions fish) \
      --zsh <($out/bin/rc completions zsh)
  '';

  passthru.updateScript = nix-update-script { };

  meta = {
    description = "Rust S3 CLI client for S3-compatible object storage";
    homepage = "https://github.com/rustfs/cli";
    changelog = "https://github.com/rustfs/cli/releases/tag/v${finalAttrs.version}";
    license = with lib.licenses; [
      mit
      asl20
    ];
    maintainers = with lib.maintainers; [ ];
    mainProgram = "rc";
  };
})
