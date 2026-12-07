# 2026-12-07: atop exits at boot and records nothing until the next boot

## What happened

After a reboot, the host checks failed on `atop recording (30 s, after a crash)`:
`atop.service` was `failed`, and the newest file in `/var/log/atop/` ended before the
reboot. The service had started at boot and ended in the same second:

```text
atop.service: Main process exited, code=exited, status=53/n/a
#threads (544) < #procs (545)
atop.service: Failed with result 'exit-code'.
```

Rocky Linux 10.2, atop 2.11.1 from EPEL. Nothing was recorded after that boot, which
is the time atop is there for: the minutes before the next hang or crash.

## Cause

atop counts processes and threads in `/proc` one after the other and stops with exit
code 53 when it finds fewer threads than processes. During boot, processes start and
end between the two counts, so a count can come out inconsistent. atop 2.9.0 added
the consistency check; atop 2.12.0 lists "improved sanity check for number of threads
versus number of processes". The unit EPEL ships has no `Restart=`, so one bad sample
at start leaves atop off until the next boot.

## Fix

A drop-in that starts atop again after a failure; 10 seconds later the boot rush is
over:

```sh
mkdir -p /etc/systemd/system/atop.service.d
printf '[Service]\nRestart=on-failure\nRestartSec=10s\n' > /etc/systemd/system/atop.service.d/10-restart.conf
systemctl daemon-reload
systemctl restart atop
```

`scripts/provision-debug-tools.sh` (`run.sh debug-tools`) writes it.

## Check

```sh
systemctl show atop -p Restart -p RestartUSec    # on-failure, 10s
systemctl is-active atop                         # active, also right after a reboot
```

`scripts/host-checks.sh` checks that atop runs and has written a file.

## References

- atop releases (2.12.0: "Improved sanity check for number of threads versus number of
  processes"): https://github.com/Atoptool/atop/releases
- systemd `Restart=`:
  https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html#Restart=
