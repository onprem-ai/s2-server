# Option: one GPU

Optional. The standard S2 has two GPUs ([01 BOM](../01-bom.md), item 5). This page lists
only what differs with one, for a new machine and for a two-GPU machine that gives up
a GPU.

## When to use it

The models the machine will serve fit on one GPU (96 GB), or the budget allows one
GPU now and a second later. Everything else stays the same: chassis, both GPU fans,
the fan duct, the power supply and the power limit. A second GPU can be added later
with the same steps in reverse.

The cost: no model larger than one GPU, and no tensor-parallel model.

## Slot

The GPU goes in **PCIEX16(G5)_1** (GPU 0, `01:00.0`); PCIEX16(G5)_2 stays empty
([slot plan](../02-assembly.md#slot-plan)). With the second slot empty, the board gives
the first slot all 16 lanes: the GPU runs at **Gen5 x16** instead of x8. A GPU in the
second slot alone would get only x8, and the fan configuration below expects GPU 0.

Check after the first boot:

```sh
for d in $(lspci -D -d 10de: | awk '/3D|VGA/{print $1}'); do
  echo "$d: x$(cat /sys/bus/pci/devices/$d/current_link_width) of x$(cat /sys/bus/pci/devices/$d/max_link_width)"
done                    # one line, 0000:01:00.0: x16 of x16
```

## Fans

Both GPU fans stay: they sit in series in the duct and the single GPU still needs
their full pressure at 500 W. fan2go reads **one** GPU temperature instead of two.
[`provision-phase-6-fan2go-config.sh`](../scripts/provision-phase-6-fan2go-config.sh)
writes one sensor and one curve per GPU it finds, so the standard step does it:

```sh
bash ~/s2-scripts/run.sh fan2go-config host-checks
```

## Removing a GPU from a two-GPU machine

1. Undeploy every model that uses the GPU in slot 2 (in the control plane, or all of
   them).
2. Power off and take the GPU out of **PCIEX16(G5)_2**.
3. Boot. Until the next step, fan2go cannot read the missing GPU and stops its fan
   controllers: both GPU fans run at **full speed**. Loud, and safe.
4. `bash ~/s2-scripts/run.sh fan2go-config host-checks`: fan2go for one GPU, then the
   host checks. Expected: every check passes that passed before; the GPU's PCIe line
   shows x16.
5. The fan2go configuration is a planned change for AIDE
   ([04](../04-provisioning.md) Phase 7): read the next report, then
   `sudo /usr/local/sbin/aide-accept`.
6. The platform's inference node finds the GPUs again when it starts; check that the
   machine shows one GPU under **Servers** in the control plane.

Adding a GPU later: the same steps, with the GPU going into PCIEX16(G5)_2.

## What changes later

- **[01 BOM](../01-bom.md):** item 5, quantity 1.
- **[05 Acceptance](../05-acceptance.md):** the GPU thermal test and gpu-burn run on
  one GPU; the same limits apply. At hand-off, the model that uses every GPU is a
  one-GPU model: there is no tensor-parallel test.
- **[Machine record](../machine-record.md):** note "one GPU" and the slot; for a machine
  that gave up a GPU, the removed GPU's serial number and the date.
