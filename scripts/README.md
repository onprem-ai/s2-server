# Scripts

The runbook's steps as scripts, in order. Copy the folder to the machine
(`~/s2-scripts/`) and run them through **`run.sh`**, as the admin user, in the shared
tmux session ([AGENTS.md](../AGENTS.md)):

```sh
bash ~/s2-scripts/run.sh phases-2-4                               # then reboot
bash ~/s2-scripts/run.sh phase-5 fan2go-build                     # then the fan unplug test
bash ~/s2-scripts/run.sh fan2go-config aide host-checks gpu-thermal accept-short
S2_ADDRESS=<host address>/<prefix length> S2_GATEWAY=<gateway> bash ~/s2-scripts/run.sh bond   # reboot, then: run.sh bond
bash ~/s2-scripts/run.sh accept-long                              # unattended, hours
```

`run.sh` asks for the `sudo` password **once** and keeps `sudo` alive for every step
of the call (no 5-minute timeout between them), runs each step as root with absolute
paths, writes one log per step to `~/s2-logs/`, carries on after a failed step and
ends with one summary. Variables whose names start with `S2_` are handed to the steps. Do not call the scripts with `sudo bash -c "..."` yourself:
inside it `~` is root's home and the scripts are not found. Each is safe to run again; each prints what it did and
stops at the first real problem.

Every script is **self-contained**: it installs or creates everything it uses itself, or,
when it needs an earlier script's result (the driver, fan2go), stops at once with
`STOP: ... run <script> first`. It never relies on a manual step or on what happened to
be on the machine where it was written. Test a changed script on a machine that has
not seen it, or check each command's prerequisites by reading it. Logs go to the home of the user who ran `sudo`.

Rocky Linux 10 only for now; on Ubuntu 24.04 follow the runbook's Ubuntu blocks.

| Order | Script | Runbook | Attended? |
|---|---|---|---|
| 0a | `os-install-check.sh` (`run.sh os-install-check`) | [04](../04-provisioning.md) Phase 1, "The unattended install", step 6: the installed system is what the kickstart installs (accounts, layout, no desktop) | Short: PASS/FAIL list |
| 0a1 | `provision-disk-encryption.sh` (`run.sh disk-encryption`) | [04](../04-provisioning.md) Phase 1, "Disk encryption": the recovery passphrase onto the encrypted disks (from the copied file `~/os-disk.pw`), the install passphrase off, the TPM binding checked or made anew. Again after a BIOS update or a board change that leaves the machine asking for the passphrase ([06](../06-operations.md)) | Short; then one restart with the remote console open |
| 0a2 | `provision-ssh-no-root.sh` (`run.sh ssh-no-root`) | [04](../04-provisioning.md) Phase 1, "SSH access": `PermitRootLogin no`. Only for a machine installed by hand or before the kickstart set it | Short |
| 0b | `provision-debug-tools.sh` (`run.sh debug-tools`) | [04](../04-provisioning.md) Phase 1, "Admin tools": tmux, atop recording, htop, nvtop, ... | Short |
| 1 | `provision-phases-2-4.sh` | [04](../04-provisioning.md) Phases 2 to 4: updates, inventory, NVIDIA driver, kernel parameters | Yes: may stop for a reboot (new kernel); Secure Boot must be off ([03](../03-bring-up.md)) |
| 2 | reboot | | |
| 3 | `provision-phase-5.sh` | [04](../04-provisioning.md) Phase 5: Docker, NVIDIA Container Toolkit | Short |
| 3b | `provision-docker-address-pool.sh` (`run.sh docker-pool`; `S2_DOCKER_POOL=<network>/<prefix>` for another range) | [04](../04-provisioning.md) Phase 5, "Docker's address pool": every Docker network from one range the site does not use (default 10.248.0.0/16); lists networks still outside it and how to move them. Before the platform install, and again when the machine moves to a network that overlaps | Short; restarts Docker |
| 4 | `provision-phase-6-fan2go-build.sh` | [04](../04-provisioning.md) Phase 6: sensors, fan2go built for Rocky, `fan2go detect`, fan RPMs | Short; then the fan unplug test by hand |
| 5 | `provision-phase-6-fan2go-config.sh` | [04](../04-provisioning.md) Phase 6: configuration and service | About 2 minutes (fan measurement) |
| 5b | `provision-aide.sh` (`run.sh aide`) | [04](../04-provisioning.md) Phase 7: AIDE (system paths only), nightly check, 3 years of reports | A few minutes (baseline) |
| 5c | `provision-bmc-usb.sh` (`run.sh bmc-usb`) | [04](../04-provisioning.md) Phase 7, "The IPMI card's USB link": fixed link-local address, no route, matched by MAC. Without it every boot waits about a minute for DHCP on that link | Short |
| 5d | `provision-phase-7-bond.sh` (`S2_ADDRESS=<host address>/<prefix length> S2_GATEWAY=<gateway> [S2_DNS=<dns server>] run.sh bond`) | [04](../04-provisioning.md) Phase 7, "Two ports, one address": both ports as the active-backup bond `bond0` with a fixed address. Two runs with one reboot between them; on a machine with the bond, changes its address at once | Yes: a reboot, with the BMC's remote console open |
| 5e | `provision-phase-7-bond-undo.sh` (`run.sh bond-undo`) | The way back from 5d, from the BMC's remote console: installer names again, DHCP on both ports. Then reboot | Only when 5d left the machine unreachable |
| 6 | `host-checks.sh` | [05](../05-acceptance.md) section 2 | Short: PASS/FAIL list |
| 7 | `accept-gpu-thermal.sh` | [05](../05-acceptance.md) GPU thermal, 10 minutes | Watch it |
| 8 | `accept-short.sh` | [05](../05-acceptance.md) disk health and a short run of every long test | About 3 minutes |
| 9 | `accept-long.sh` | [05](../05-acceptance.md) memory, disks, GPU stability | No: hours, unattended |
| 10 | `provision-platform.sh` (`run.sh platform`) | [05](../05-acceptance.md) section 4: stops when the release or the installer changed since the last check; else ports 443 and 3443, the installer, `EXECUTION_CLASS=container`, `doctor --verify-containers` | After every acceptance check passed; needs internet. Then at once `platform-admin.sh` (below) |

These scripts run on the **operator's computer** instead (macOS or Linux), all but the
last before the machine has an operating system. The password scripts make a machine's
passwords and its disk recovery passphrase without showing them
([credentials.md](../credentials.md)); `os-kickstart.sh` installs the operating
system from the template in `kickstart/`. The last one runs later, right after the
platform install, and creates the platform's first administrator:

| Script | Runbook | Attended? |
|---|---|---|
| `bmc-set-passwords.sh <bmc address> <host name> --op-vault <vault>` | [02](../02-assembly.md) IPMI and power test, steps 3 to 5: new random passwords for both IPMI card accounts, stored in the password manager first, never shown to a person or an AI agent | Short |
| `nanokvm-setup.sh <nanokvm address> <host name> --op-vault <vault>` | [02](../02-assembly.md) NanoKVM, step 3: new random admin password and the MCP key for the NanoKVM, stored in the password manager first; nobody sees either. Runs on the operator's computer. |
| `ops-password.sh <host name> --op-vault <vault>` | [04](../04-provisioning.md) Phase 1: the random password of the OS administrator `ops` (console and `sudo`), generated and stored before the install. Touches no machine | Short |
| `disk-password.sh <host name> --op-vault <vault>` | [04](../04-provisioning.md) Phase 1, "Disk encryption": the random recovery passphrase of the encrypted disks, generated and stored before the install. Touches no machine | Short |
| `os-kickstart.sh <host name> --release <x.y> [--raid0] [--ssh-key <file>] --serve <address> [--serve-on <ssh host>]` | [04](../04-provisioning.md) Phase 1, "The unattended install": fills `kickstart/rocky10.ks.in` for one machine and serves it to the Rocky Linux installer. With `--serve-on` it is served from another machine in the S2's network (install over the network, without a stick). The machine that boots it has both NVMe disks erased | Runs while the install runs (about 10 minutes) |
| `accept-boot-cycles.sh <host name> <ssh target> <bmc address> --op-vault <vault> [--warm N] [--cold N]` | [05](../05-acceptance.md) "Boot cycles": warm reboots and power cycles through the IPMI card, the host checks after every boot; stops at the first GPU missing or new FAIL. Needs the scripts on the machine and the gpu-burn image (`run.sh gpu-thermal`) | About 4 minutes a cycle; unattended, but the SSH key must work without an unlock for the whole run |
| `platform-admin.sh <host name> <ssh target> --op-vault <vault>` | [05](../05-acceptance.md) section 4, "First administrator": creates the platform user `admin`, password generated unseen and stored first | At once after `run.sh platform` |

Hands-on tests (power loss, network failover) have no script: they need a person at the
machine. The BMC power cycles are part of `accept-boot-cycles.sh`.
