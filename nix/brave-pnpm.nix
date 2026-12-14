{ pkgs, chromiumVersion }:
if pkgs.lib.versionAtLeast chromiumVersion "159" then
  pkgs.pnpm_11.override {
    nodejs-slim = pkgs.nodejs-slim_26;
    version = "11.28.11";
    hash = "sha512-dAGE0Q+B9dWxZb6IVg7numJAbEE0iWq8J6WAEJ7sL0fB5B2RJRyUTCyrq8scIkYXmeu3LeLsYlryAwsONsc1ow==";
  }
else
  pkgs.pnpm_11
