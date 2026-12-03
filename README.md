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
| `--install` | back up the installed Asterisk (`/usr/sbin/asterisk`, modules), `make install`, restart (when `asterisk.service` is running or enabled; otherwise restart it yourself); refused while calls are active. A tree that is already built and tested is installed without rebuilding |
| `--force` | rebuild an existing tree of that version (with `24-current`: download the newest release again) |
| `--src DIR` | use the five repositories in `DIR` instead of cloning them (your own changes) |
| `--ci` | also check that the AMR and EVS patches apply in both orders; compiler warnings in the patched files fail |

Work directory: `/usr/src/asterisk-hd-voice` (`BASE=...` to change it): the repositories, the libraries, the build
tree `asterisk-<version>-hd-voice`, logs and backups. The build tree keeps Asterisk's default module selection, with the
open-source Opus module instead of the closed binary `codec_opus` that `make install` would otherwise download. The
installed modules do not need anything from the work directory (libopus, vo-amrwbenc and EVS are linked in), so it
may be deleted after the installation; builds before 2026-12-03 linked `codec_evs.so` against a shared
`lib3gpp-evs.so` in the work directory: rebuild those with `--force`.

### 32-bit ARM (armhf)

Also tested on Debian 12 armhf (32-bit programs on a 64-bit kernel, e.g. Raspberry Pi OS 32-bit). `compile.sh` detects
it and adapts on its own:

- `PJ_POOL_ALIGNMENT 8` for the bundled pjproject: its NEON code stores 64-bit members with 8-byte alignment into
  4-byte aligned pool memory, which ends in a SIGBUS on every incoming call (`pj_ice_sess_create`);
- the unit tests run with UBSan only (AddressSanitizer does not work for 32-bit programs on a 64-bit kernel) and link
  `-latomic`.

The build takes much longer than on a PC; start it in `screen` or `tmux`.

## What the script checks before it installs

1. every patch applies (dry run on a scratch copy first; nothing is touched if one fails),
2. Asterisk and all codec modules build,
3. the unit tests of the payload formats (AMR/AMR-WB, EVS), the mode rules (AMR mode-set/period/neighbor, EVS
   bandwidth and rates) and the G.711/G.722 concealer pass (with AddressSanitizer and UBSan),
4. every codec module loads in a throw-away Asterisk instance.

## After the installation

- `modules.conf` with `autoload=no`: load `res_format_attr_amr.so`, `codec_amr.so`, `res_format_attr_evs.so`,
  `codec_evs.so`, `res_format_attr_opus.so`, `codec_opus_open_source.so`, `res_codec_align.so`,
  `func_jitterbuffer.so`, and `noload => codec_opus.so`. They can be loaded with `module load` without a restart
  (format attribute modules first).
- `codecs.conf`: the Opus encoder settings, for example

	  [opus]
	  type=opus
	  packet_loss=10
	  complexity=10
	  max_bandwidth=full
	  signal=voice
	  application=voip
	  fec=1
	  dtx=1

- `pjsip.conf`: allow the codecs on your endpoints, e.g. `allow = !all,evs,opus,amrwb,g722,alaw,ulaw,amr` on a VoLTE
  trunk; `set_var = CODEC_ALIGN=yes` on phones and `CODEC_ALIGN=any` on trunks that accept codec re-INVITEs. Leave
  lines that only carry fax (G.711 fax, T.38) on `alaw`/`ulaw`.
- A test call from the CLI (`channel originate PJSIP/<number>@<trunk> application Echo`) needs `res_clioriginate.so`
  and `app_echo.so`, which an `autoload=no` system often does not load: `module load` them for the test.
- The configuration options are described in the READMEs of the five repositories.

## Provider notes

What real calls showed; providers change their networks, so treat this as a hint, not a guarantee.

- **Deutsche Telekom** (fixed line, IMS, SIP over TLS with SRTP): offered `evs,opus,amrwb,g722,alaw,ulaw,amr`, an
  incoming call came up with **EVS** and a call to a mobile with **AMR-WB**. Codec re-INVITEs (e.g. to G.722) are
  accepted, so `CODEC_ALIGN=any` works on these trunks.

## EVS legal note

The EVS codec is the **3GPP/ETSI reference implementation (TS 26.443)**, which `--with-evs` downloads from 3gpp.org; it
is copyrighted by its authors and not covered by an open-source license, and EVS is subject to patents (licensing pool).
Check whether your use is permitted before you build and run the transcoder. Without `--with-evs`, EVS calls are
passed through (no transcoding), which does not need the reference code.

## Measured speech quality

Which loss protection pays off, measured on the production build (2026-12-01): 36 s of German speech, pre-encoded per
codec, sent with **random** packet loss (the same pattern for every stream) into Asterisk, decoded there with all the
loss handling of the set and transcoded to G.722; the G.722 output scored against the clean original with
[ViSQOL](https://github.com/google/visqol) v3 in speech mode (MOS-LQO, 4.58 at best).

| Stream | 0 % | 2 % | 5 % | 10 % | 15 % | 20 % |
|---|---|---|---|---|---|---|
| AMR-WB 23.85 kbit/s | 4.39 | 4.29 | 4.12 | 3.98 | 3.73 | 3.54 |
| AMR-WB 23.85 + redundancy | 4.39 | 4.36 | 4.39 | 4.31 | 4.26 | 4.19 |
| EVS 24.4 kbit/s | 4.48 | 4.41 | 4.20 | 4.09 | 3.78 | 3.39 |
| EVS 24.4 + redundancy | 4.48 | 4.48 | 4.47 | 4.41 | 4.39 | 4.26 |
| EVS 13.2 kbit/s | 4.22 | 4.12 | 3.94 | 3.71 | 3.39 | 3.08 |
| EVS 13.2 channel-aware (offset 3) | 3.80 | 3.74 | 3.63 | 3.53 | 3.36 | 3.12 |
| Opus 24 kbit/s wideband | 4.44 | 4.44 | 4.31 | 4.20 | 4.02 | 3.80 |
| Opus 24 kbit/s + in-band FEC | 4.40 | 4.41 | 4.29 | 4.32 | 4.19 | 4.01 |

What the set does with it:

- **Redundancy** (the frame before each packet once more) is the strongest protection for AMR-WB and EVS. It is
  switched on when the peer reports **3 %** loss (off below 1 %; it doubles the bit-rate, which matters little next to
  the RTP/UDP/IP overhead of 20 ms packets).
- **EVS channel-aware mode** has to drop to 13.2 kbit/s and is worse than plain 24.4 kbit/s at every loss rate measured,
  so `codec_evs` no longer switches to it automatically (a peer's partial copies are still decoded).
- **Opus FEC** costs almost nothing at low loss and helps from about 10 %: `adaptive_fec` follows the reported loss.
- Not measured here: bursty loss (radio), and the CMR request for a lower AMR mode, which helps against congestion only.

Tools: `asterisk-evs/tests/enc_evs.c` (EVS speech encoder, plain or channel-aware), `repack_evs ... red`,
`asterisk-amr/tests/gen_pkts.c` with `GEN_PCM=`, `asterisk-opus/tests/opus_pkts.c`, and `sip_amr_test.py` with
`AMR_TEST_LOSS=<percent>` (random loss, fixed seed) and `AMR_TEST_JITTER=<ms>`.

## Continuous integration

`.github/workflows/set-build.yml` runs `compile.sh --ci --with-evs` on Ubuntu 24.04. It is called on every push of the five
repositories (with the pushed commit and the default branches of the others) and weekly here, against Asterisk 24.0.0
and the newest 24.x, so a new Asterisk release that breaks a patch is noticed at once.

## License

MIT (this script and the workflows), see `LICENSE`. The five repositories have their own licenses (public domain
for asterisk-amr and asterisk-evs, GPL-2.0 for the others), and Asterisk is GPL-2.0.
