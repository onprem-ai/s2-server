# Option: 16-core CPU (Ryzen 9 9950X) with the SilverStone XED120S cooler

Optional. The standard S2 has the 12-core AMD Ryzen 9 9900X with the Thermalright
Peerless Assassin 120 Mini ([01 BOM](../01-bom.md), items 2 and 3). This page lists only
what differs with the 16-core Ryzen 9 9950X. The two parts change together: the 9950X
needs the stronger cooler.

**Not built yet.** The values below are the vendors' specifications. The first machine
built this way does the checks under "Before the first build" and records the results
here.

## When to use it

The machine needs more CPU next to the GPUs: 16 cores and 32 threads instead of 12 and
24. Board, RAM, GPUs, chassis, power supply and all other parts stay the same; the
9950X is the same AM5 platform (Granite Ridge) with the same 16 PCIe 5.0 lanes for the
two GPU slots.

The cost: more heat and more fan noise at full load.

## What differs

| | Standard | This option |
|---|---|---|
| CPU | AMD Ryzen 9 9900X, 12 cores, 24 threads | AMD Ryzen 9 9950X, 16 cores, 32 threads |
| CPU power | 120 W TDP, up to 162 W package power | 170 W TDP, up to 230 W package power |
| CPU temperature limit | 95 C | 95 C |
| CPU cooler | Thermalright Peerless Assassin 120 Mini, 135 mm high; no wattage rating from the vendor | SilverStone XED120S (SST-XED120S), 145 mm high, rated for 240 W |
| Cooler fan | 120 x 25 mm, up to 1500 rpm, 0.20 A | 120 x 30 mm, 800 to 3000 rpm, 0.35 A, 44.9 dBA, dual ball bearing |
| Spare height under the 148 mm chassis limit | 13 mm | 3 mm |

The 9950X at full load gives off about 68 W more heat than the 9900X. With the
standard cooler the 9900X already reaches 84 to 85 C during a GPU burn
([cpu-cooler](../hardware/cpu-cooler/)), so the 9950X does not go on that cooler.

## The cooler: SilverStone XED120S

[Product page](https://www.silverstonetek.com/en/product/info/coolers/xed120s/), read
2026-12-22.

| Item | Value |
|---|---|
| Sockets | AMD AM5, AM4; Intel LGA1851, LGA1700 |
| Size | 120 x 120 x 145 mm (W x D x H), 972 g |
| Heat pipes | 6 of 6 mm, dual heatsink |
| Rated CPU power | 240 W |
| Fan | 120 x 30 mm, 4-pin PWM, 800 to 3000 rpm, 102 CFM, 8.24 mm H2O, 0.35 A at 12 V, 44.9 dBA |
| Airflow | Front to back, the same direction as the chassis ([02](../02-assembly.md#airflow)) |

**It fits only because the S2 is built without the chassis's expansion card
retainer:** the cooler height limit is then 148 mm, with the retainer it would be
137 mm ([chassis](../hardware/chassis/)).

## Before the first build

1. **Height:** with the cooler mounted, the chassis lid closes without touching it.
   The vendor figures leave 3 mm.
2. **Width:** the 120 mm wide heatsink and its fan clear the RAM modules and the GPU in
   PCIEX16(G5)_1 on the ASUS ProArt X870E-CREATOR WIFI.
3. **Temperature:** the CPU stays below 95 C during the GPU burn of
   [05 Acceptance](../05-acceptance.md); record the highest value here.

## What changes later

- **[01 BOM](../01-bom.md):** item 2 is the Ryzen 9 9950X, item 3 the SilverStone
  XED120S.
- **[02 Assembly](../02-assembly.md):** step 2 mounts the XED120S, its fan blowing
  towards the rear of the chassis like the standard cooler. Its fan goes on the same
  CPU fan header.
- **Power budget ([01 BOM](../01-bom.md), PSU):** up to 230 W of CPU instead of 162 W,
  about 1.4 kW in total instead of 1.3 kW; still well inside the 2200 W supply.
- **[04 Provisioning](../04-provisioning.md) Phase 6:** the CPU fan stays on the
  firmware curve; set it steep enough for 230 W.
- **[Machine record](../machine-record.md) and
  [acceptance certificate](../acceptance-certificate.md):** write "Ryzen 9 9950X" and
  the cooler model.
