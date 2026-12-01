# asterisk-hd-voice

**One script that builds, tests and installs Asterisk 24 with HD voice codecs: AMR and AMR-WB, 3GPP EVS (the VoLTE
codec, opt-in), open-source Opus with libopus 1.6, packet loss concealment for G.711/G.722, and codec alignment so
Asterisk does not transcode when both parties share a codec.** It is the build used on a production system (VoLTE
and SIP trunks, DECT phones, softphones), checked weekly against the newest Asterisk 24 release.

[![build](https://github.com/gongsearch/asterisk-hd-voice/actions/workflows/build.yml/badge.svg)](https://github.com/gongsearch/asterisk-hd-voice/actions/workflows/build.yml)

## What you get

| Repository | What it adds |
|---|---|
| [asterisk-amr](https://github.com/gongsearch/asterisk-amr) (branch `asterisk-24`) | AMR and AMR-WB: transcoding and pass-through, the complete RFC 4867 payload format, redundancy and CMR rate adaptation |
| [asterisk-evs](https://github.com/gongsearch/asterisk-evs) (branch `asterisk-24`) | 3GPP EVS (the VoLTE codec): transcoding and pass-through, channel-aware mode, CMR, EVS AMR-WB IO <-> AMR-WB |
| [asterisk-opus](https://github.com/gongsearch/asterisk-opus) (branch `asterisk-24`) | open-source Opus transcoding with libopus 1.6: FEC, DRED, deep PLC, FEC adapted to the reported loss |
| [asterisk-plc](https://github.com/gongsearch/asterisk-plc) | packet loss concealment for G.711 and G.722 |
| [asterisk-codec-align](https://github.com/gongsearch/asterisk-codec-align) | re-INVITEs bridged call legs to a common codec, so Asterisk does not transcode; comfort noise for DTX legs, RTCP quality samples, the codecs a peer offered |
| **asterisk-hd-voice** (this repository) | `compile.sh`: builds, tests and installs all of them |

`compile.sh` also builds the libraries the modules are linked with statically (they do not touch your system's
libraries):

- **libopus 1.6.1** with Deep REDundancy (DRED), deep PLC and OSCE (checked against xiph.org's SHA-256 sums);
- **vo-amrwbenc** from git at a pinned commit: 0.1.3 plus the 2025 fix for overflow distortion on loud input (not
  released, not in the distributions);
- with `--with-evs`: the **3GPP EVS reference implementation** (TS 26.443 v19.0.0, downloaded from 3gpp.org).

## Quick start (Debian 13 / Ubuntu 24.04)

	sudo apt install build-essential autoconf automake libtool pkg-config git curl unzip patch \
	    libedit-dev libxml2-dev uuid-dev libsqlite3-dev libssl-dev libopencore-amrnb-dev libopencore-amrwb-dev \
	    libvo-amrwbenc-dev libopus-dev libspeexdsp-dev
	git clone https://github.com/gongsearch/asterisk-hd-voice.git
	sudo ./asterisk-hd-voice/compile.sh 24-current              # build and test only
	sudo ./asterisk-hd-voice/compile.sh 24-current --install    # then install it (backup first, restart)

Add `--with-evs` to both calls for the EVS transcoder (read the [legal note](#evs-legal-note) first).

| Option | |
|---|---|
| `<version>` | `24.0.0`, `24.1.0`, ... or `24-current` (the newest 24.x release) |
| `--with-evs` | also build the 3GPP EVS reference implementation and the EVS transcoder; without it EVS is pass-through only |
| `--install` | back up the installed Asterisk (`/usr/sbin/asterisk`, modules), `make install`, restart; refused while calls are active. A tree that is already built and tested is installed without rebuilding |
| `--force` | rebuild an existing tree of that version (with `24-current`: download the newest release again) |
| `--src DIR` | use the five repositories in `DIR` instead of cloning them (your own changes) |
| `--ci` | also check that the AMR and EVS patches apply in both orders; compiler warnings in the patched files fail |

Work directory: `/usr/src/asterisk-hd-voice` (`BASE=...` to change it): the repositories, the libraries, the build
tree `asterisk-<version>-hd-voice`, logs and backups. The build tree keeps Asterisk's default module selection, with the
open-source Opus module instead of the closed binary `codec_opus` that `make install` would otherwise download.

## What the script checks before it installs

1. every patch applies (dry run on a scratch copy first; nothing is touched if one fails),
2. Asterisk and all codec modules build,
3. the unit tests of the payload formats (AMR/AMR-WB, EVS), the mode rules (AMR mode-set/period/neighbor, EVS
   bandwidth and rates) and the G.711/G.722 concealer pass (with AddressSanitizer and UBSan),
4. every codec module loads in a throw-away Asterisk instance.

## After the installation

- `modules.conf` with `autoload=no`: load `res_format_attr_amr.so`, `codec_amr.so`, `res_format_attr_evs.so`,
  `codec_evs.so`, `codec_opus_open_source.so`, `res_codec_align.so`, `func_jitterbuffer.so`, and `noload => codec_opus.so`.
- `pjsip.conf`: allow the codecs on your endpoints, e.g. `allow = !all,evs,opus,amrwb,g722,alaw,ulaw,amr` on a VoLTE
  trunk; `set_var = CODEC_ALIGN=yes` on phones and `CODEC_ALIGN=any` on trunks that accept codec re-INVITEs.
- The configuration options are described in the READMEs of the five repositories.

## EVS legal note

The EVS codec is the **3GPP/ETSI reference implementation (TS 26.443)**, which `--with-evs` downloads from 3gpp.org; it
is copyrighted by its authors and not covered by an open-source license, and EVS is subject to patents (licensing pool).
Check whether your use is permitted before you build and run the transcoder. Without `--with-evs`, EVS calls are
passed through (no transcoding), which does not need the reference code.

## Continuous integration

`.github/workflows/set-build.yml` runs `compile.sh --ci --with-evs` on Ubuntu 24.04. It is called on every push of the five
repositories (with the pushed commit and the default branches of the others) and weekly here, against Asterisk 24.0.0
and the newest 24.x, so a new Asterisk release that breaks a patch is noticed at once.

## License

MIT (this script and the workflows), see `LICENSE`. The five repositories have their own licenses (public domain
for asterisk-amr and asterisk-evs, GPL-2.0 for the others), and Asterisk is GPL-2.0.
