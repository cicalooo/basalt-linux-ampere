# Local Patches

`scripts/fetch-source.sh` applies any `*.patch` files in this directory (in lexical order) via `git am` on top of `giocom/basalt-3060X2@bf3dceaf75170317ae4419620c2b7e192eed241c`.

No patches at this level: the pinned `sm86-rtx3060` commit builds cleanly for RTX 3090 (`sm_86`) without patches.

`sm86-glimmer-rtx3090/` is not applied by that script. Its patches go on the local 0.10.0 merge, `sm86-glimmer-rtx3090@e1e10a38e` (not pushed to the fork):

- `0001`: Muse Glimmer 1.5 reads video (engine commit `9bf637141`).
- `0002`: its prompt attention runs on `sm_86` (engine commit `74ca90d07`).
