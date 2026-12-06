# Local Patches

`scripts/fetch-source.sh` applies any `*.patch` files in this directory (in lexical order) via `git am` on top of `giocom/basalt-3060X2@bf3dceaf75170317ae4419620c2b7e192eed241c`.

Currently empty: the pinned `sm86-rtx3060` commit builds cleanly for RTX 3090 (`sm_86`) without patches.
