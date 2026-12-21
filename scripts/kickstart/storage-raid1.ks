# Default layout: one RAID 1 mirror over both NVMe disks, everything on it.
# EFI system partition 1 GB and /boot 2 GB as RAID 1 too, so either disk boots alone.
# The large array is encrypted (LUKS2) below LVM: /, swap and every later volume.
# The passphrase here is the install passphrase, replaced after the first boot.
ignoredisk --only-use=nvme0n1,nvme1n1
zerombr
clearpart --all --initlabel --drives=nvme0n1,nvme1n1
part raid.11 --size=1024 --ondisk=nvme0n1
part raid.12 --size=1024 --ondisk=nvme1n1
part raid.21 --size=2048 --ondisk=nvme0n1
part raid.22 --size=2048 --ondisk=nvme1n1
part raid.31 --size=1 --grow --ondisk=nvme0n1
part raid.32 --size=1 --grow --ondisk=nvme1n1
raid /boot/efi --device=efi --level=1 --fstype=efi raid.11 raid.12
raid /boot --device=boot --level=1 --fstype=xfs raid.21 raid.22
raid pv.01 --device=pv --level=1 --encrypted --luks-version=luks2 --passphrase=@DISK_INSTALL_PASSPHRASE@ raid.31 raid.32
volgroup rl pv.01
logvol swap --vgname=rl --name=swap --recommended
logvol / --vgname=rl --name=root --fstype=xfs --size=1 --grow
