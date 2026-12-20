# Milestone D plan: release v0.2.0

**Status: in progress.** D0–D2 done 2026-12-20: the image ships the scope (bitstreams, tools, `de10-scope` service), checked by a dry run of the service on the dev board, `board-test.sh` 24 passed; D3 docs written. Left: D4, the release image on a fresh card.

Goal: a v0.2.0 SD card image that boots straight into the scope. Plug in
a monitor and the waveform and spectrum are on it; open
`http://<board>:8080` and they are in the browser too. No copying files
to the board, no `de10-overlay` by hand. It is also a known-good point to
come back to before G changes the scope.

A slim release (decided 2026-12-20): the image and a short path through
the docs, not the photos, video and full rewrite of `fpga.md` and
`background.md` the roadmap first had in D2 and D3. Those can come with
G's v1.0.

Builds on everything since v0.1.0: B (ADC block and IIO driver), C (DMA
and the web scope), E (FFT) and F (HDMI). Part of the scope product in
[roadmap.md](roadmap.md#d-release-v020-after-e-and-f).

## What the image is missing today

What v0.1.0's image has and what the scope needs, checked against
`bsp/scripts/build-image.sh`, `bsp/rootfs/` and the Makefile:

| Part | In the image today | Needed |
|---|---|---|
| Kernel, patched `i2c-altera` (`CONFIG_I2C_ALTERA=m`) | yes | — |
| `ltc2308_ctrl.ko`, `adv7513_scope.ko` (`make modules` → `lib/modules/.../updates/`) | yes | — |
| `adc.dtbo`, `base.dtbo` (`make dtbs`, every `hw/<design>/<design>.dtso`) | yes | — |
| `adc.rbf`, `base.rbf` in `/lib/firmware` (named by the overlays' `firmware-name`) | **no**: only an optional `RBF` as `soc_system.rbf`, which `make release` refuses | both bitstreams |
| `lwpio`, `seqcheck`, `scope-stream` (`make sw`) | **no** | in `/usr/local/bin` |
| The scope at boot | **no**: no `de10-overlay@` unit enabled (the dev board has `@base`, set by hand) | `de10-overlay@adc` enabled |
| `scope-stream` at boot, the screen's labels | **no** | a `de10-scope` service |
| `board-test.sh` | platform and the B-era ADC read | also: overlay applied, both IIO devices, HDMI `vic`, `scope-stream` answering on 8080 |

The bitstreams are the catch: Quartus (12 GB) is not in CI, which builds
the release, and `out/` is not in git. See [the open question](#open-question).

## Steps

| Step | What | Done when |
|---|---|---|
| D0 | Plan | This file; the open question decided |
| D1 | The image ships the scope | Bitstreams in `/lib/firmware`; the three tools in `/usr/local/bin`; `de10-overlay@adc` and `de10-scope` enabled |
| D2 | `board-test.sh` covers the scope | Read-only checks: `adc` applied, `ltc2308` and `ltc2308-fft` IIO devices, ADV7513 `connected` / `vic 4`, text layer on, `scope-stream` serving its page |
| D3 | Docs | `getting-started.md` ends at the live scope (monitor and browser, with how to wire the pot); README's results for B–F in one table; CHANGELOG v0.2.0 |
| D4 | Release | `make release` from a clean tree passes its checks; the image flashed to a **spare** SD card boots into the scope with no command typed; `board-test.sh` passes on it. You tag v0.2.0 and push; CI builds the public release |

D4 is the real test: a fresh card, power on, picture. Flashing is
yours (`flash.sh` asks for `yes`); use a second card so the current dev
card and its `~/e4`, `~/f6` files stay as they are.

## `de10-scope` service

One small shell script and unit, started after `de10-overlay@adc`:

- write the screen's labels with `lwpio text` (the dB scale, a title),
  as `f6-test.sh` does now;
- run `scope-stream`, restarted if it stops.

Both run as root: `scope-stream` writes the IIO sysfs files and a module
parameter, and `lwpio` maps `/dev/mem`. systemd keeps the rest out of
reach (`ProtectSystem=strict`, `ProtectHome`, `NoNewPrivileges`). A
user of its own needs udev rules that hand those files to a group: a G
item.

The FFT and HDMI need nothing: the drivers set them up when the overlay
binds them, and the FPGA draws the screen alone.

## Open question

How the bitstreams get into a CI-built image:

1. **Commit them** as `hw/<design>/prebuilt/<design>.rbf` (6.7 MB each),
   with a `.sha256` and the commit they were built from; `make image`
   installs them, `make fpga` users can still build their own. Simple,
   and the release is the same image anyone builds. The cost: 13 MB in
   git history per rebuild that gets committed.
2. **Attach them to the release** as separate files built on this PC; the
   image without them, a getting-started step to copy them over. Keeps git
   small, but the image no longer boots into the scope on its own.
3. **Quartus in CI.** 12 GB per run and about 10 minutes of build; the
   most reproducible, the most work.

## Decisions

| Question | Decision |
|---|---|
| Full D or slim | Slim (2026-12-20): image, board test, a short docs path; photos, video and the long docs wait for G |
| Bitstreams in a CI-built image | Committed as `hw/<design>/prebuilt/` (2026-12-20), with `make prebuilt`; both rebuilt from 6ec1ce5 are bit for bit the files tested on the board |
