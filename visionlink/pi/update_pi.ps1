# update_pi.ps1 -- send the VisionLink glasses files to the Pi, set up the
# speaker amp, install, and reboot. Run in PowerShell on the laptop:
#
#     cd C:\Users\asus\Downloads\visionlink\visionlink\pi
#     .\update_pi.ps1 -Amp pam8403                      # PAM8403 amp (pins L / R / GND)
#     .\update_pi.ps1 -Amp max98357a                    # MAX98357A amp (pins LRC / BCLK / DIN)
#     .\update_pi.ps1 -Amp pam8403 -PiAddress 192.168.1.30
#
# The laptop must reach the Pi over the network: the same Wi-Fi, or the
# glasses' own hotspot (VisionLink-xxxx, address 10.42.0.1) while the camera
# view is open on the phone. You'll be asked for the Pi password.
# If PowerShell refuses to run scripts:
#     powershell -ExecutionPolicy Bypass -File .\update_pi.ps1 -Amp pam8403

param(
    [Parameter(Mandatory = $true)][ValidateSet("pam8403", "max98357a")][string]$Amp,
    [string]$PiAddress = "10.42.0.1",
    [string]$PiUser = "visionlink"
)

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$Files = @("speech.py", "visionlink_service.py", "battery.py", "config.py", "hotspot.py",
           "camera_stream.py", "setup_speaker.sh", "install.sh")
$Target = "${PiUser}@${PiAddress}"

Write-Host "Pi: $Target   Amp: $Amp"

Write-Host "`n[1/2] Copying files to the Pi (~/visionlink-update)..."
ssh $Target "mkdir -p ~/visionlink-update"
if ($LASTEXITCODE -ne 0) { Write-Host "Could not reach the Pi at $PiAddress. Is it on and on the same network?"; exit 1 }
scp @Files "${Target}:~/visionlink-update/"
if ($LASTEXITCODE -ne 0) { Write-Host "Copy failed."; exit 1 }

Write-Host "`n[2/2] Setting up the speaker, installing, and rebooting..."
$remote = @(
    "cd ~/visionlink-update",
    # Needs internet; on the glasses' hotspot it's skipped (aplay is usually there already).
    "(sudo apt-get install -y alsa-utils python3-smbus2 || echo 'apt skipped (no internet)')",
    "sudo bash setup_speaker.sh $Amp",
    "sudo install -m 644 speech.py battery.py config.py hotspot.py camera_stream.py /opt/visionlink/",
    "sudo install -m 755 visionlink_service.py /opt/visionlink/",
    "echo UPDATED-OK",
    "sudo reboot"
) -join " && "
ssh -t $Target $remote
Write-Host "`nThe Pi is restarting (about 30 s). Then test the speakers on the Pi:"
Write-Host "    ssh $Target `"speaker-test -c 2 -t wav -l 1`""
Write-Host "With L in and R in joined, you hear one of 'Front Left' / 'Front Right', on both speakers."
