# Option for compute-only nodes (options/raid0-compute-only.md): RAID 0 over both NVMe
# disks. EFI system partition and /boot on the first disk only: the firmware cannot read
# a RAID 0, and with RAID 0 the system needs both disks anyway.
ignoredisk --only-use=nvme0n1,nvme1n1
zerombr
clearpart --all --initlabel --drives=nvme0n1,nvme1n1
part /boot/efi --fstype=efi --size=1024 --ondisk=nvme0n1
part /boot --fstype=xfs --size=2048 --ondisk=nvme0n1
part raid.31 --size=1 --grow --ondisk=nvme0n1
part raid.32 --size=1 --grow --ondisk=nvme1n1
raid pv.01 --device=pv --level=0 raid.31 raid.32
volgroup rl pv.01
logvol swap --vgname=rl --name=swap --recommended
logvol / --vgname=rl --name=root --fstype=xfs --size=1 --grow
