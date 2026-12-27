# GPU link stuck at 2.5 GT/s after a power-on, then Xid 79

**Date:** 2026-12-27
**GPU:** NVIDIA RTX PRO 6000 Blackwell Server Edition, two per machine, x8 each
**Board:** ASUS ProArt X870E-CREATOR WIFI, second GPU slot PCIEX16(G5)_2

## Summary

- **What happened:** On one S2, the GPU in the second slot fell off the bus (`Xid 79`,
  then `Xid 154` "Node Reboot Required") twice: two seconds after the driver loaded on
  the boot after a power cut, and later while a model loaded on both GPUs. Every load
  test before had passed: gpu-burn for an hour, thermal, no Xid.
- **The sign before it:** on those boots the link had trained at **2.5 GT/s x8 and
  stayed there under load**. A healthy link idles at 2.5 GT/s and comes back to
  32 GT/s within a second of load.
- **Card or slot:** a known-good card in the same slot showed the same stuck link once,
  after the machine had been unplugged and moved. It then passed 12 warm reboots and 19
  power cycles through the IPMI card, each with a gpu-burn link check. So the fault
  follows the slot or the full power-on, not only the first card.

## What it means for acceptance

- A fault that shows only after some power-ons passes every load test. The acceptance
  now repeats power-ons: `scripts/accept-boot-cycles.sh` (warm reboots and power cycles
  through the IPMI card, host checks after each) and the power-loss test with the
  host checks afterwards ([05](../05-acceptance.md), "Boot cycles", "Power loss").
- The host checks read the link speed **under load** (a short gpu-burn on every idle GPU)
  and the AER error counters. A speed read at idle says nothing.
- A power cycle through the IPMI card keeps the power supply's standby on. Pulling the
  cord is a harder power-on; the stuck link showed up after that kind and never after a
  card power cycle.

## What to do when it shows up

1. Reseat the card, check the power cables at both ends.
2. Repeat the power-on that showed it (pull the cord for 30 s), several times.
3. Swap the two GPUs: a fault that follows the card is the card's; one that stays is
   the slot's or the board's. Forcing that slot to Gen4 in the BIOS is a stopgap.
