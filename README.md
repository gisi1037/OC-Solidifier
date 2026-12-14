# OC Solidifier

Convert AE2 processing patterns in an ME Interface to GregTech Fluid Solidifier recipes on GTNH 2.9.1. The script preserves the original output and count, scales consumed items and fluids, and leaves reusable molds and circuits in the machine.

## Install in OpenOS

Install an Internet Card, then run this on an OpenOS computer with a writable disk and access to raw.githubusercontent.com.

```sh
wget https://raw.githubusercontent.com/gisi1037/OC-Solidifier/main/solid.lua /bin/solid.lua
```

To update an existing installation, add `-f` after `wget`. The recipe catalog is bundled in the script.

## Convert patterns

Connect an Adapter to an ME Interface. Keep it idle while editing and run from a writable directory for backups. Test one pattern first.

```sh
solid preview
solid apply slot=1
solid apply
```

Preview makes no changes. Apply saves a numbered backup before rewriting inputs, checks each write, and prints the undo command. Keep the backup until you have tested crafting. Use the actual filename printed by the script.

```sh
solid undo solid-abcdefgh-1.bak
```

| Option | Purpose |
| --- | --- |
| `solid list` | List compatible interface addresses. |
| `solid preview addr=abcd` | Select a unique address prefix. |
| `solid preview side=2` | Specify a multipart interface side from 0 to 5. |
| `solid apply pick=4:2` | Choose the second recipe offered for slot 4. Repeat for other ambiguous slots. |

The catalog was generated from 28,360 GTNH 2.9.1 recipes. Matching uses item ID, metadata and NBT. Only processing patterns with one distinct item output and a whole number of recipe runs are eligible. Unresolved slots block the selected batch. Use `slot=N` to process one slot independently. Server recipe changes may require a new catalog.

Pattern edits use multiple calls. Avoid moving patterns or issuing crafts during conversion. If power is interrupted, check the affected slots before restoring the backup.
