# 2026-11-16: vm.panic_on_oom turns one out-of-memory into a reboot loop

## What happened

An inference model whose engine keeps a large table in host memory (about 27 GiB,
driver-mapped, not charged to the container's memory cgroup) was started while a
second engine loaded its weights. Host RAM and swap ran out. With `vm.panic_on_oom = 1`
and `kernel.panic = 10` the kernel panicked and the machine rebooted. After the reboot
the inference platform started the same model again, host RAM ran out again, and the
machine rebooted again: about every 2.5 minutes, more than 800 times in a day and a
half, until a person stopped it.

The kernel crash dumps (kdump) held the cause, in every one of them:

```text
... invoked oom-killer: gfp_mask=0x140cca(GFP_HIGHUSER_MOVABLE|__GFP_COMP), order=0, oom_score_adj=0
Kernel panic - not syncing: Out of memory: system-wide panic_on_oom is enabled
```

## Cause

`vm.panic_on_oom = 1` replaces the kernel's out-of-memory killer with a panic. The
killer would have ended the largest process (the engine) and kept the machine and
every other service running. A reboot does not remove the cause: whatever filled the
memory starts again. Software that runs nothing on the host outside containers and
manages its own containers (an inference platform restarts its models) repeats the
out-of-memory after every boot.

The setting also does not protect against what it was set for: a machine that hangs in
memory reclaim never reaches an out-of-memory event
([260925](260925-host-test-memory-exhaustion-thrash-crash.md)).

## Fix

`vm.panic_on_oom = 0`, the kernel's default: the out-of-memory killer ends a process,
the machine stays up, and the software that started the process sees it exit and can
report why. `kernel.panic = 10` stays: a real kernel panic still reboots.

On a machine provisioned earlier:

```sh
sed -i 's/^vm.panic_on_oom = 1$/vm.panic_on_oom = 0/' /etc/sysctl.d/60-onprem-ai.conf
sysctl --system
```

## How to check

```sh
sysctl -n vm.panic_on_oom   # 0
sysctl -n kernel.panic      # 10
```

`scripts/host-checks.sh` checks both.

## References

- Linux kernel documentation, `vm.panic_on_oom`:
  https://docs.kernel.org/admin-guide/sysctl/vm.html#panic-on-oom
