#!/bin/bash
# asterisk-hd-voice: build, test and (optionally) install Asterisk 24 with the whole set
#   asterisk-amr (AMR, AMR-WB), asterisk-evs (EVS, opt-in transcoding), asterisk-opus (open-source Opus, libopus 1.6),
#   asterisk-plc (G.711/G.722 packet loss concealment), asterisk-codec-align (no transcoding when both share a codec)
#
#   compile.sh <version> [--with-evs] [--install] [--force] [--src DIR] [--ci]
#     version     24.0.0, 24.1.0, ... or 24-current (the newest 24.x release of downloads.asterisk.org)
#     --with-evs  also build the 3GPP EVS reference implementation (downloaded from 3gpp.org) and the EVS transcoder;
#                 read the legal note in the README first. Without it, EVS is pass-through only.
#     --install   after a successful build and test: back up the installed Asterisk, make install, restart it
#                 (refused while calls are active); a tree that is already built is installed without rebuilding
#     --force     remove an existing build tree of that version first
#     --src DIR   use the five repositories in DIR instead of cloning them from GitHub (CI, local changes)
#     --ci        CI mode: also dry-run the AMR and EVS patches in both orders, fail on compiler warnings
#
# Environment: BASE (work directory, default /usr/src/asterisk-hd-voice), OPUS_VERSION, VO_COMMIT, JOBS.
# Debian/Ubuntu packages: see the README (build-essential autoconf automake libtool pkg-config git curl unzip patch
# libedit-dev libxml2-dev uuid-dev libsqlite3-dev libssl-dev libopencore-amrnb-dev libopencore-amrwb-dev
# libvo-amrwbenc-dev libopus-dev libspeexdsp-dev).
set -euo pipefail
OPUS_VERSION=${OPUS_VERSION:-1.6.1}                                # libopus built into codec_opus_open_source
VO_COMMIT=${VO_COMMIT:-884dd247dbeb6b2bd2cd3291c4872de95700291f}   # vo-amrwbenc git: 0.1.3 + the 2025-02 overflow fix
EVS_ZIP=26443-j00.zip                                              # TS 26.443 v19.0.0 (codec 16.3.0)
BASE=${BASE:-/usr/src/asterisk-hd-voice}
JOBS=${JOBS:-$(nproc)}
REPOS="asterisk-amr:asterisk-24 asterisk-evs:asterisk-24 asterisk-opus:asterisk-24 asterisk-plc:main asterisk-codec-align:main"
VER=""; EVS=0; INSTALL=0; FORCE=0; LOCAL=""; CI=0
while [ $# -gt 0 ]; do
	case "$1" in
		--with-evs) EVS=1 ;;
		--install) INSTALL=1 ;;
		--force) FORCE=1 ;;
		--src) LOCAL=$(cd "$2" && pwd); shift ;;
		--ci) CI=1 ;;
		-h|--help) sed -n '2,19p' "$0"; exit 0 ;;
		-*) echo "unknown option $1" >&2; exit 1 ;;
		*) VER=$1 ;;
	esac
	shift
done
[ -n "$VER" ] || { sed -n '5,14p' "$0"; exit 1; }
if [ -n "${GITHUB_ACTIONS:-}" ]; then
	say() { echo "::endgroup::"; echo "::group::$*"; }; die() { echo "::endgroup::"; echo "::error::$*"; exit 1; }
else
	say() { echo "== $*"; }; die() { echo "!! $*" >&2; exit 1; }
fi
SRC=${LOCAL:-$BASE/src}; DEPS=$BASE/deps; LOG=$BASE/logs
# 32-bit ARM userland (also on a 64-bit kernel): pjproject pool alignment, and the sanitizers need libatomic
case "$(dpkg --print-architecture 2>/dev/null || uname -m)" in armhf|armel|armv7*|armv6*) ARCH32=1; SANLIBS=-latomic ;; *) ARCH32=0; SANLIBS="" ;; esac
mkdir -p "$BASE" "$SRC" "$DEPS" "$LOG"

# --- 1. the five repositories
say "repositories"
for rb in $REPOS; do
	r=${rb%%:*}; b=${rb#*:}
	if [ -z "$LOCAL" ]; then
		if [ -d "$SRC/$r/.git" ]; then
			git -C "$SRC/$r" fetch -q origin "$b" && git -C "$SRC/$r" checkout -q "$b" && git -C "$SRC/$r" reset -q --hard "origin/$b"
		else
			git clone -q --branch "$b" "https://github.com/gongsearch/$r.git" "$SRC/$r"
		fi
	fi
	[ -d "$SRC/$r" ] || die "$SRC/$r missing"
	echo "   $r $(git -C "$SRC/$r" log -1 --format='%h %cs %s' 2>/dev/null | cut -c1-90)"
done

# --- 2. libraries built here (static, PIC): libopus with DRED/deep PLC/OSCE, vo-amrwbenc with the overflow fix, EVS
#     (all linked into the modules: nothing to install next to them, the work directory may be deleted)
OPUSDIR=$DEPS/opus-$OPUS_VERSION
if [ ! -f "$OPUSDIR/lib/libopus.a" ]; then
	say "libopus $OPUS_VERSION (static, DRED, deep PLC, OSCE)"
	t=$(mktemp -d)
	curl -fsSL -o "$t/opus.tar.gz" "https://downloads.xiph.org/releases/opus/opus-$OPUS_VERSION.tar.gz"
	curl -fsSL https://downloads.xiph.org/releases/opus/SHA256SUMS.txt | grep " opus-$OPUS_VERSION.tar.gz\$" \
		| sed "s| opus-$OPUS_VERSION.tar.gz| $t/opus.tar.gz|" | sha256sum -c --quiet || die "libopus: checksum mismatch"
	tar xzf "$t/opus.tar.gz" -C "$t"
	(cd "$t/opus-$OPUS_VERSION" && ./configure --prefix="$OPUSDIR" --disable-shared --enable-static --with-pic \
		--enable-dred --enable-deep-plc --enable-osce --disable-doc --disable-extra-programs && make -j"$JOBS" && make install) \
		> "$LOG/opus.log" 2>&1 || { tail -20 "$LOG/opus.log"; rm -rf "$OPUSDIR"; die "libopus build failed"; }
	rm -rf "$t"
fi
VODIR=$DEPS/vo-amrwbenc-${VO_COMMIT:0:7}
if [ ! -f "$VODIR/lib/libvo-amrwbenc.a" ]; then
	say "vo-amrwbenc ${VO_COMMIT:0:7} (static)"
	t=$(mktemp -d)
	git clone -q https://git.code.sf.net/p/opencore-amr/vo-amrwbenc "$t/src" && git -C "$t/src" checkout -q "$VO_COMMIT" \
		|| die "vo-amrwbenc: clone/checkout failed"
	(cd "$t/src" && autoreconf -fi && ./configure --prefix="$VODIR" --disable-shared --enable-static --with-pic \
		&& make -j"$JOBS" && make install) > "$LOG/vo-amrwbenc.log" 2>&1 \
		|| { tail -20 "$LOG/vo-amrwbenc.log"; rm -rf "$VODIR"; die "vo-amrwbenc build failed"; }
	rm -rf "$t"
fi
EVSDIR=$DEPS/3gpp-evs
EVSCONF=(--without-3gpp-evs)
if [ "$EVS" = 1 ]; then
	# the stamp names the vo-amrwbenc build whose clashing symbols were renamed (see below)
	if [ ! -f "$EVSDIR/lib/lib3gpp-evs.a" ] || [ ! -f "$EVSDIR/lib/.renamed-for-vo-${VO_COMMIT:0:7}" ]; then
		rm -rf "$EVSDIR"   # also an older work directory with a shared lib3gpp-evs.so, which the linker would prefer
		say "3GPP EVS reference implementation ($EVS_ZIP)"
		t=$(mktemp -d)
		curl -fsSL -o "$t/$EVS_ZIP" "https://www.3gpp.org/ftp/Specs/archive/26_series/26.443/$EVS_ZIP"
		(cd "$t" && unzip -qq "$EVS_ZIP" && unzip -qq 26443-*-ANSI-C_source_code.zip && cd c-code && chmod +r ./lib_*/*.h \
			&& mkdir -p "$EVSDIR/include/3gpp-evs" "$EVSDIR/lib" && cp ./lib_*/*.h "$EVSDIR/include/3gpp-evs/" \
			&& DEBUG=0 RELEASE=1 CFLAGS='-DNDEBUG -fPIC -O2' make -j"$JOBS" && cd build \
			&& printf 'long frame = 0;\n' > frame_counter.c && cc -O2 -fPIC -c frame_counter.c \
			&& evs_objs=$(ls ./*.o | grep -vE '/(decoder|encoder)\.o$') \
			&& dup=$(comm -12 <(nm -g --defined-only $evs_objs | awk 'NF==3{print $3}' | sort -u) \
				<(nm -g --defined-only "$VODIR/lib/libvo-amrwbenc.a" | awk 'NF==3{print $3}' | sort -u)) \
			&& { [ -z "$dup" ] || for o in $evs_objs; do \
				objcopy $(for d in $dup; do printf -- '--redefine-sym %s=evs_%s ' "$d" "$d"; done) "$o"; done; } \
			&& echo "symbols also in vo-amrwbenc, renamed to evs_*: $(echo $dup)" \
			&& ar rcs "$EVSDIR/lib/lib3gpp-evs.a" $evs_objs \
			&& touch "$EVSDIR/lib/.renamed-for-vo-${VO_COMMIT:0:7}") \
			> "$LOG/evs.log" 2>&1 || { tail -20 "$LOG/evs.log"; rm -rf "$EVSDIR"; die "EVS reference build failed"; }
		rm -rf "$t"
	fi
	EVSCONF=(--with-3gpp-evs="$EVSDIR")
fi

# --- 3. Asterisk source
TARBALL=$BASE/asterisk-$VER.tar.gz
if [ ! -f "$TARBALL" ] || { [ "$VER" = 24-current ] && [ "$FORCE" = 1 ]; }; then   # 24-current: refetch with --force
	say "downloading asterisk-$VER.tar.gz"
	curl -fsSL -o "$TARBALL.part" "https://downloads.asterisk.org/pub/telephony/asterisk/asterisk-$VER.tar.gz" \
		|| die "download failed (version $VER?)"
	mv "$TARBALL.part" "$TARBALL"
fi
TOP=$(set +o pipefail; tar tzf "$TARBALL" | head -1 | cut -d/ -f1)
REAL=${TOP#asterisk-}
TREE=$BASE/$TOP-hd-voice
BUILD=1
if [ -e "$TREE" ]; then
	if [ "$FORCE" = 1 ]; then
		rm -rf "$TREE"
	elif [ "$INSTALL" = 1 ] && [ -f "$TREE/.hd-voice-ok" ]; then
		BUILD=0; say "$TREE is built and tested: installing it"
	else
		die "$TREE exists (--force rebuilds it; --install installs it if the build was complete)"
	fi
fi

layer() { # dir repo patches...
	local dir=$1 repo=$2 d p; shift 2
	for d in codecs include res; do [ -d "$SRC/$repo/$d" ] && cp -r "$SRC/$repo/$d" "$dir/"; done
	for p in "$@"; do
		if ! (cd "$dir" && patch -p0 --forward --batch < "$SRC/$repo/$p" > "$LOG/patch-$repo-$p.log" 2>&1); then
			grep -E "FAILED|can't find|Reversed|rejects" "$LOG/patch-$repo-$p.log" | head -20 >&2
			return 1
		fi
		grep -E "fuzz" "$LOG/patch-$repo-$p.log" | sed "s|^|   $repo/$p: |" || true
	done
}
upstream_fix() { # dir repo patch: an upstream fix, applied only if this Asterisk version does not contain it yet
	local dir=$1 repo=$2 p=$3
	[ -f "$SRC/$repo/$p" ] || return 0
	(cd "$dir" && patch -p0 -R --dry-run -s < "$SRC/$repo/$p" > /dev/null 2>&1) && return 0
	if ! (cd "$dir" && patch -p0 --forward --batch < "$SRC/$repo/$p" > "$LOG/patch-$repo-$p.log" 2>&1); then
		grep -E "FAILED|can't find|Reversed|rejects" "$LOG/patch-$repo-$p.log" | head -20 >&2
		return 1
	fi
}
apply_set() { # dir [order of amr/evs]
	local dir=$1 r
	for r in ${2:-amr evs}; do
		if [ "$r" = amr ]; then layer "$dir" asterisk-amr codec_amr.patch build_tools.patch || return 1
		else layer "$dir" asterisk-evs codec_evs.patch build_evs.patch || return 1; fi
	done
	# asterisk/asterisk#2361 (G.722 decoder offset), upstream since 20/22/23/24 releases after 2026-12-02
	upstream_fix "$dir" asterisk-plc codec_g722_offset.patch \
		&& layer "$dir" asterisk-plc codec_plc.patch && layer "$dir" asterisk-opus \
		&& cp "$SRC/asterisk-codec-align/res_codec_align.c" "$dir/res/"
}

if [ "$BUILD" = 1 ]; then
say "patches on $TOP (dry run first)"
PRISTINE=$(mktemp -d "$BASE/.pristine.XXXXXX")
tar xzf "$TARBALL" -C "$PRISTINE" --strip-components=1
ORDERS=("amr evs"); [ "$CI" = 1 ] && ORDERS+=("evs amr")   # the AMR and EVS patches touch the same files
for order in "${ORDERS[@]}"; do
	check=$(mktemp -d "$BASE/.check.XXXXXX"); cp -a "$PRISTINE/." "$check/"
	apply_set "$check" "$order" > /dev/null || { rm -rf "$check" "$PRISTINE"; die "the patches do not apply to $TOP (order $order) - see $LOG"; }
	echo "   order $order: ok"
	rm -rf "$check"
done
mv "$PRISTINE" "$TREE"
apply_set "$TREE" "amr evs" > /dev/null
# 32-bit ARM userland: pjproject aligns pool memory to 4 bytes, but BUILD_NATIVE NEON code stores 64-bit members
# 8-byte aligned -> SIGBUS (seen in pj_ice_sess_create on every incoming call, Asterisk 24.0.0 / pjproject 2.17 armhf)
case "$ARCH32" in
	1)
		printf '\n/* asterisk-hd-voice: 32-bit ARM, NEON 8-byte stores into pool memory -> pools 8-aligned */\n#undef PJ_POOL_ALIGNMENT\n#define PJ_POOL_ALIGNMENT 8\n' \
			>> "$TREE/third-party/pjproject/patches/config_site.h"
		echo "   32-bit ARM: PJ_POOL_ALIGNMENT 8 for pjproject" ;;
esac

# --- 4. build
say "configure and build (log: $LOG/$TOP-build.log)"
cd "$TREE"
{
	./bootstrap.sh
	./configure --disable-xmldoc --with-jansson-bundled "${EVSCONF[@]}"
	sed -i "s|^OPUS_INCLUDE=.*|OPUS_INCLUDE=-I$OPUSDIR/include|; s|^OPUS_LIB=.*|OPUS_LIB=$OPUSDIR/lib/libopus.a -lm -Wl,--exclude-libs,ALL|" makeopts
	sed -i "s|^AMR_WB_ENCODER_INCLUDE=.*|AMR_WB_ENCODER_INCLUDE=-I$VODIR/include|; s|^AMR_WB_ENCODER_LIB=.*|AMR_WB_ENCODER_LIB=$VODIR/lib/libvo-amrwbenc.a -Wl,--exclude-libs,ALL|" makeopts
	if [ "$EVS" = 1 ]; then sed -i "s|^EVS_LIB=.*|EVS_LIB=$EVSDIR/lib/lib3gpp-evs.a -lm -Wl,--exclude-libs,ALL|" makeopts; fi
	make menuselect.makeopts
	# the open-source Opus module instead of the binary download of make install
	./menuselect/menuselect --enable codec_opus_open_source --disable codec_opus --enable res_codec_align menuselect.makeopts
	make -j"$JOBS"
} > "$LOG/$TOP-build.log" 2>&1 || { tail -40 "$LOG/$TOP-build.log"; die "build failed"; }
grep -E "^(AMR_NB|AMR_WB_DECODER|AMR_WB_ENCODER|EVS|OPUS)=" build_tools/menuselect-deps | tr '\n' ' '; echo
MODS="codecs/codec_amr.so codecs/codec_opus_open_source.so codecs/codec_g722.so codecs/codec_alaw.so codecs/codec_ulaw.so
	res/res_format_attr_amr.so res/res_format_attr_evs.so res/res_codec_align.so res/res_rtp_asterisk.so"
[ "$EVS" = 1 ] && MODS="$MODS codecs/codec_evs.so"
for m in $MODS; do [ -f "$m" ] || die "$m was not built (missing library? see $LOG/$TOP-build.log)"; done
if [ "$EVS" = 1 ] && readelf -d codecs/codec_evs.so | grep -q "NEEDED.*3gpp-evs"; then
	die "codec_evs.so is linked against a shared lib3gpp-evs (expected: static, see $LOG/$TOP-build.log)"
fi
warn=$(grep -E "codec_(amr|evs|opus_open_source|g722|alaw|ulaw)|res_format_attr_(amr|evs)|res_codec_align|res_rtp_asterisk" \
	"$LOG/$TOP-build.log" | grep -c "warning:" || true)
if [ "$warn" != 0 ]; then
	grep -A4 "warning:" "$LOG/$TOP-build.log" | head -40
	[ "$CI" = 1 ] && die "$warn compiler warnings in the patched files" || echo "   note: $warn compiler warnings in the patched files"
fi

# --- 5. tests: unit tests, then every codec module loaded in a throw-away Asterisk instance
say "unit tests"
t=$(mktemp -d)
# AddressSanitizer does not run everywhere (e.g. 32-bit ARM programs on a 64-bit kernel crash at start even when
# empty): probe it, and fall back to UBSan only
SAN="-fsanitize=address,undefined"
printf 'int main(void) { return 0; }\n' > "$t/probe.c"
if ! { gcc $SAN -o "$t/probe" "$t/probe.c" $SANLIBS && "$t/probe"; } > /dev/null 2>&1; then
	SAN="-fsanitize=undefined"; echo "   note: AddressSanitizer does not work here - unit tests with UBSan only"
fi
# the mode tests of the AMR and EVS repositories call a plain cc with ASan+UBSan: same sanitizers and libraries there
TESTPATH=$PATH
if [ -n "$SANLIBS" ] || [ "$SAN" != "-fsanitize=address,undefined" ]; then
	mkdir "$t/bin"
	printf '#!/bin/sh\nfor a; do shift; [ "$a" = -fsanitize=address,undefined ] && a="%s"; set -- "$@" "$a"; done\nexec /usr/bin/cc "$@" %s\n' \
		"$SAN" "$SANLIBS" > "$t/bin/cc"
	chmod +x "$t/bin/cc"; TESTPATH=$t/bin:$PATH
fi
gcc -O1 -Wno-unused-function $SAN -o "$t/test_amr" "$SRC/asterisk-amr/tests/test_amr.c" \
	-I"$TREE/codecs" -iquote "$TREE/include/asterisk" -I"$VODIR/include" -lopencore-amrwb "$VODIR/lib/libvo-amrwbenc.a" -lopencore-amrnb -lm $SANLIBS
"$t/test_amr" | tail -1
if [ "$EVS" = 1 ]; then
	gcc -O1 -Wno-unused-function $SAN -o "$t/test_evs" "$SRC/asterisk-evs/tests/test_evs.c" \
		-iquote "$TREE/include/asterisk" -I"$EVSDIR/include" -I"$EVSDIR/include/3gpp-evs" -L"$EVSDIR/lib" -l3gpp-evs -lm $SANLIBS
	"$t/test_evs" | tail -1
	(cd "$SRC/asterisk-evs" && PATH="$TESTPATH" bash tests/test_evs_mode.sh | tail -1)
fi
sed '/^static int reload_module/,$d' "$TREE/main/plc.c" > "$t/plc_core.c"
gcc -O1 $SAN -o "$t/test_plc" "$SRC/asterisk-plc/tests/test_plc.c" "$t/plc_core.c" \
	-I"$SRC/asterisk-plc/tests/stub" -I"$TREE/include" -I"$SRC/asterisk-plc/codecs" -lm $SANLIBS
"$t/test_plc" | tail -1
(cd "$SRC/asterisk-amr" && PATH="$TESTPATH" bash tests/test_mode_change.sh | tail -1)
rm -rf "$t"

say "loading the codec modules in a throw-away instance"
iso() { # module
	local D i ok=1 m; D=$(mktemp -d)
	mkdir -p "$D"/{etc,run,log,lib,spool}
	cp "$TREE/codecs/$1.so" "$D/"
	for m in res_sorcery_config res_format_attr_amr res_format_attr_evs res_format_attr_opus codec_resample codec_g722; do
		cp "$TREE/res/$m.so" "$D/" 2>/dev/null || cp "$TREE/codecs/$m.so" "$D/" 2>/dev/null || true
	done
	printf '[directories]\nastetcdir => %s/etc\nastmoddir => %s\nastvarlibdir => %s/lib\nastdbdir => %s/lib\nastkeydir => %s/lib\nastdatadir => %s/lib\nastagidir => %s/lib\nastspooldir => %s/spool\nastrundir => %s/run\nastlogdir => %s/log\n' \
		"$D" "$D" "$D" "$D" "$D" "$D" "$D" "$D" "$D" "$D" > "$D/etc/asterisk.conf"
	printf '[modules]\nautoload=no\nload => res_sorcery_config.so\nload => res_format_attr_amr.so\nload => res_format_attr_evs.so\nload => res_format_attr_opus.so\nload => codec_resample.so\nload => codec_g722.so\nload => %s.so\n' "$1" > "$D/etc/modules.conf"
	(cd "$D"; LD_LIBRARY_PATH="$TREE/main" timeout 30 "$TREE/main/asterisk" -C "$D/etc/asterisk.conf" -f -n -q > "$D/out.log" 2>&1 &)
	for i in $(seq 1 25); do
		if [ -S "$D/run/asterisk.ctl" ] && LD_LIBRARY_PATH="$TREE/main" "$TREE/main/asterisk" -C "$D/etc/asterisk.conf" \
			-rx "module show like $1" 2>/dev/null | grep -q Running; then ok=0; break; fi
		sleep 1
	done
	LD_LIBRARY_PATH="$TREE/main" "$TREE/main/asterisk" -C "$D/etc/asterisk.conf" -rx "core stop now" >/dev/null 2>&1 || true
	sleep 1; pkill -f "asterisk -C $D/etc" || true
	if [ $ok = 0 ]; then echo "   $1 loads (${i}s)"; rm -rf "$D"; else tail -20 "$D/out.log"; rm -rf "$D"; die "$1 does not load (crashed or hangs, output above)"; fi
}
for m in codec_amr codec_opus_open_source codec_g722 codec_alaw codec_ulaw $([ "$EVS" = 1 ] && echo codec_evs); do iso "$m"; done
date -Is > "$TREE/.hd-voice-ok"
say "built and tested: $TREE ($REAL)"
fi # BUILD

cd "$TREE"
[ "$INSTALL" = 1 ] || { echo "   install with: $0 $VER $([ "$EVS" = 1 ] && echo '--with-evs ')--install"; exit 0; }

# --- 6. install
if command -v asterisk >/dev/null && asterisk -rx "core show version" >/dev/null 2>&1; then
	n=$(asterisk -rx "core show channels count" | head -1 | cut -d" " -f1)
	[ "${n:-0}" = 0 ] || die "$n active channels - try again later"
fi
B=$BASE/backup-$(date +%F-%H%M)-before-$REAL
say "backup of the installed Asterisk -> $B"
mkdir -p "$B"
[ -e /usr/sbin/asterisk ] && cp -a /usr/sbin/asterisk "$B/"
[ -d /usr/lib/asterisk/modules ] && cp -a /usr/lib/asterisk/modules "$B/"
cp -a /usr/lib/libasterisk* "$B/" 2>/dev/null || true
say "make install"
make install > "$LOG/$TOP-install.log" 2>&1 || { tail -20 "$LOG/$TOP-install.log"; die "make install failed"; }
# restart when Asterisk runs (also when it is started by a hook and not enabled) or is enabled
if systemctl list-unit-files asterisk.service >/dev/null 2>&1 && { systemctl is-active asterisk >/dev/null 2>&1 || systemctl is-enabled asterisk >/dev/null 2>&1; }; then
	say "restart"
	systemctl restart asterisk
	for i in $(seq 1 30); do asterisk -rx "core show version" >/dev/null 2>&1 && break; sleep 1; done
	asterisk -rx "core show version"
	asterisk -rx "module show like codec_" | grep -E "amr|evs|opus|g722" || true
else
	echo "   installed; start or restart Asterisk yourself"
fi
echo "   rollback: cp -a $B/asterisk /usr/sbin/ && cp -a $B/modules/. /usr/lib/asterisk/modules/ && restart Asterisk"
