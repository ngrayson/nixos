# Yubico software (support.yubico.com "Installing Yubico Software on Linux"):
# YubiKey Manager (ykman), Yubico Authenticator, and the personalization tool.
{pkgs, ...}: {
  # The smart-card daemon; ykman and the Authenticator reach OATH/PIV through it.
  services.pcscd.enable = true;
  # udev rules so the logged-in user can open the key without root.
  services.udev.packages = [pkgs.yubikey-personalization];
  environment.systemPackages = with pkgs; [
    yubikey-manager
    yubioath-flutter
    yubikey-personalization
  ];
}
