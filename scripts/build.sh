#!/usr/bin/env bash
#
# Build the Hi3798MV100 mainline kernel (7.4.0-rc5) and pack a ready-to-flash
# uImage for /dev/mmcblk0p6.
#
set -euo pipefail

KVER="7.4-rc5"
KSHA="fe6ff8d5d675c01793b9f051d16055dd4aa75244"
PATCHES_REPO="https://github.com/histb-mainline/patches.git"

HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${WORK:-$HERE/build}"
OUT="$WORK/out"
JOBS="${JOBS:-$(nproc)}"
CROSS="${CROSS:-arm-linux-gnueabihf-}"
MAKE_ARGS=(ARCH=arm CROSS_COMPILE="$CROSS")

# Neutral build identity: keeps the builder's username/hostname out of the
# kernel version string that ends up in /proc/version.
export KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-hinas}"
export KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-mv100}"
export KBUILD_BUILD_TIMESTAMP="${KBUILD_BUILD_TIMESTAMP:-$(date -u +%Y-%m-%d)}"

msg() { printf '\033[1;32m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

for t in make gcc "$CROSS"gcc bison flex quilt dtc mkimage; do
	command -v "$t" >/dev/null || die "missing tool: $t"
done

mkdir -p "$WORK" "$OUT"
cd "$WORK"

# ---------------------------------------------------------------- kernel tree
if [ ! -d "linux-$KVER" ]; then
	TARBALL="linux-$KVER.tar.gz"
	if [ ! -s "$TARBALL" ]; then
		msg "downloading linux $KVER"
		for url in \
			"https://ghfast.top/https://github.com/torvalds/linux/archive/refs/tags/v$KVER.tar.gz" \
			"https://github.com/torvalds/linux/archive/refs/tags/v$KVER.tar.gz" \
			"https://cdn.kernel.org/pub/linux/kernel/v7.x/testing/linux-$KVER.tar.xz"
		do
			echo "  trying $url"
			if curl -fL --retry 3 -o "$TARBALL" "$url"; then
				break
			fi
			rm -f "$TARBALL"
		done
		[ -s "$TARBALL" ] || die "cannot download kernel $KVER"
	fi
	msg "extracting"
	mkdir -p extract
	rm -rf extract/*
	case "$TARBALL" in
	*.tar.xz) tar xJf "$TARBALL" -C extract ;;
	*)        tar xzf "$TARBALL" -C extract ;;
	esac
	SRC=$(find extract -maxdepth 1 -mindepth 1 -type d | head -1)
	[ -n "$SRC" ] || die "no directory inside $TARBALL"
	mv "$SRC" "linux-$KVER"
	rm -rf extract
fi
[ -d "linux-$KVER" ] || die "kernel tree not found after extraction"
KDIR="$WORK/linux-$KVER"

# ------------------------------------------------------------------- patches
if [ ! -d patches/.git ]; then
	msg "cloning histb-mainline/patches"
	git clone --depth 1 "$PATCHES_REPO" patches
fi
(cd patches && ls *.patch > series)

msg "applying the histb-mainline series (this takes ~20 s)"
(cd "$KDIR" && quilt --quiltrc="$WORK/patches/quilt.conf" push -a)

msg "applying this repo's patch"
(cd "$KDIR" && patch -p1 --batch --forward < "$HERE/patches/0001-hi3798mv100-blkdevparts-and-hinas-board.patch")

cp "$HERE/dts/hi3798mv100-hinas.dts" "$KDIR/arch/arm/boot/dts/hisilicon/"

# -------------------------------------------------------------------- config
msg "installing config"
cp "$HERE/config/config-7.4.0-rc5-hinas" "$KDIR/.config"
(cd "$KDIR" && make "${MAKE_ARGS[@]}" olddefconfig >/dev/null)

# --------------------------------------------------------------------- build
msg "building zImage + dtbs (jobs=$JOBS)"
(cd "$KDIR" && make "${MAKE_ARGS[@]}" -j"$JOBS" zImage dtbs)

msg "building runtime modules"
MODS=(
	drivers/net/tun.ko
	drivers/block/zram/zram.ko
	net/netfilter/nf_conntrack.ko
	net/netfilter/nf_nat.ko
	net/netfilter/x_tables.ko
	net/netfilter/xt_tcpudp.ko
	net/netfilter/xt_TCPMSS.ko
	net/netfilter/xt_mark.ko
	net/netfilter/xt_conntrack.ko
	net/netfilter/xt_comment.ko
	net/netfilter/xt_REDIRECT.ko
	net/netfilter/xt_MASQUERADE.ko
	net/netfilter/nf_tables.ko
	net/ipv4/netfilter/nf_defrag_ipv4.ko
	net/ipv4/netfilter/ip_tables.ko
	net/ipv4/netfilter/iptable_filter.ko
	net/ipv4/netfilter/iptable_nat.ko
	net/ipv4/netfilter/iptable_mangle.ko
	net/ipv6/netfilter/nf_defrag_ipv6.ko
	net/ipv6/netfilter/ip6_tables.ko
	net/ipv6/netfilter/ip6table_filter.ko
	net/ipv6/netfilter/ip6table_nat.ko
	net/ipv6/netfilter/ip6table_raw.ko
	net/ipv6/netfilter/ip6table_mangle.ko
)
# Building single modules needs the MODPOST symbol table; the direct-boot
# config builds most drivers in, so just build them one by one.
(cd "$KDIR" && KBUILD_MODPOST_WARN=1 make "${MAKE_ARGS[@]}" -j"$JOBS" "${MODS[@]}")

# --------------------------------------------------------------------- image
msg "packing uImage"
cat "$KDIR/arch/arm/boot/zImage" \
    "$KDIR/arch/arm/boot/dts/hisilicon/hi3798mv100-hinas.dtb" > "$OUT/zImage-dtb"
mkimage -A arm -O linux -T kernel -C none \
	-a 0x02000000 -e 0x02000000 \
	-n "Linux-${KVER#v}-hinas" \
	-d "$OUT/zImage-dtb" "$OUT/uImage" >/dev/null
rm -f "$OUT/zImage-dtb"

msg "packing modules"
mkdir -p "$OUT/modroot/lib/modules/7.4.0-rc5"
for m in "${MODS[@]}"; do
	[ -f "$KDIR/$m" ] || die "module not built: $m"
	install -D -m 644 "$KDIR/$m" "$OUT/modroot/lib/modules/7.4.0-rc5/$m"
done
# keep depmod happy about the metadata files not being part of the tarball
(cd "$OUT/modroot" && tar czf "$OUT/modules-7.4.0-rc5.tar.gz" lib)

sha256sum "$OUT/uImage" "$OUT/modules-7.4.0-rc5.tar.gz" | tee "$OUT/sha256sums.txt"

msg "done"
ls -lh "$OUT/uImage" "$OUT/modules-7.4.0-rc5.tar.gz"
echo
echo "image size: $(( $(stat -c %s "$OUT/uImage") )) bytes (p6 is 20971520)"
warning=""
[ "$(stat -c %s "$OUT/uImage")" -le 20971520 ] || warning="IMAGE TOO BIG FOR p6!"
[ -z "$warning" ] || die "$warning"
