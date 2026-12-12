{
  available,
  required,
  revision,
}:
let
  # nixpkgs drops test data from its Chromium snapshot. These two files are
  # inputs to Brave's v1.101.63 patches and must be present in the patch phase.
  testFile = name: hash: {
    path = "chrome/test/data/webui/settings/${name}";
    url = "https://raw.githubusercontent.com/chromium/chromium/feb46ee808abee961e9321277b70b55697d3f8ad/chrome/test/data/webui/settings/${name}";
    inherit hash;
  };
  testFiles =
    if required == "159.0.8154.59" then
      [
        (testFile "personalization_options_test.ts" "sha256-TnFgqKtAoEuqZtlrzgNjYe0NJpd3bhLtiMIILEzetJA=")
        (testFile "sync_test_util.ts" "sha256-bsJFuriqiLp6zaIhnZ5T6byka5OM2S+rvOYEcak94qY=")
      ]
    else
      [ ];
  useBackport =
    available == "159.0.8154.58"
    && required == "159.0.8154.59"
    && revision == "dddaafb376caed960222ec039fe068737c3bb2db";
in
{
  inherit testFiles;
  version = if useBackport then required else available;
  # Chromium feb46ee808abee961e9321277b70b55697d3f8ad has exactly one
  # parent (the .58 tag) and changes only chrome/VERSION. DEPS is identical.
  patch = if useBackport then ../patches/chromium-159.0.8154.59.patch else null;
}
