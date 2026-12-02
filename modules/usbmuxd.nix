{ pkgs, ... }:

{
  # iPhone-over-USB support: usbmuxd is what lets the ipheth kernel driver
  # (USB tethering) and tools like ideviceinfo/idevicepair talk to the phone
  # at all -- without it the phone still enumerates on USB (lsusb/dmesg see
  # it) but nothing above the kernel driver can use it.
  services.usbmuxd.enable = true;

  environment.systemPackages = [ pkgs.libimobiledevice ];
}
