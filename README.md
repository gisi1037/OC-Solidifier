# OC Solidifier

Convert AE2 processing patterns in an ME Interface to GregTech Fluid Solidifier recipes on GTNH 2.9.1. The script preserves the original output and count, scales consumed items and fluids, and leaves reusable molds and circuits in the machine.

## Install in OpenOS

Install an Internet Card and use a writable OpenOS disk with at least 200 KiB free. Run these commands to install or update.

```sh
wget -f https://raw.githubusercontent.com/gisi1037/OC-Solidifier/main/install.lua /home/solid-install.lua
/home/solid-install.lua
solid list
```

The installer downloads a pinned version into `/bin`, verifies the on-disk size, checksum and Lua syntax, and keeps a backup of the previous script. The bundled recipe catalog makes the script larger than the standard 64 KiB OpenComputers temporary drive. Do not stage it in `/tmp`. If you saw "unfinished long string", rerun the installer above. Use `df` to check free space.

## Convert patterns

Connect an Adapter to the computer's OC network and place it against the ME Interface. Keep the interface idle while editing and run from a writable directory for backups. Test one pattern first.

The script checks every visible component for pattern editing support, including synchronized methods. It detects full blocks and checks all six sides of multipart interfaces. A single match is selected automatically. If several match, use the address and optional side printed by `solid list` to select one.

```sh
solid list
solid preview
solid apply slot=1
solid apply
```

Every apply command scans and resolves the current patterns. Preview is optional. There is no separate resolve step.

To convert all resolved slots and leave the rest alone, run:

```sh
solid apply --skip-errors
```

This reports skipped slots, including ambiguous matches, unsupported outputs and quantities that cannot be produced exactly. If a write fails, the script restores and verifies that slot before continuing. It stops if recovery cannot be verified, an input changes during processing, or a backup fails. Plain `solid apply` still blocks the batch on any unresolved slot.

Apply saves a numbered backup before rewriting inputs, checks each write, and prints the undo command. Keep the backup until you have tested crafting. Use the actual filename printed by the script.

```sh
solid undo solid-abcdefgh-1.bak
```

| Option | Purpose |
| --- | --- |
| `solid list` | Show detected addresses, sides and missing driver methods. |
| `solid preview addr=abcd` | Select a unique address prefix. |
| `solid preview side=2` | Specify a multipart interface side from 0 to 5. |
| `solid apply pick=4:2` | Choose the second recipe offered for slot 4. Repeat for other ambiguous slots. |

If discovery finds zero matches, run `components` in OpenOS. An Adapter can expose the attached device under its driver's name. Check that the computer can see the device and that the Adapter face touching the ME Interface is enabled. A device that only exposes inventory methods cannot rewrite AE2 patterns.

The catalog was generated from 28,360 GTNH 2.9.1 recipes. Matching uses item ID, metadata and NBT. Only processing patterns with one distinct item output and a whole number of recipe runs are eligible. Use `slot=N` to process one slot independently. Server recipe changes may require a new catalog.

Pattern edits use multiple calls. Avoid moving patterns or issuing crafts during conversion. If power is interrupted, check the affected slots before restoring the backup.
