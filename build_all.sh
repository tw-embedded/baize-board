#!/bin/bash

set -e

SOC_DEBUG=1
ANDROID_BUILD_TYPE="userdebug"

MP_DIR="$(pwd)/_cache/mount_points"
MISC_PATH="$(pwd)/supporting"

function build_board() {
	if [ ! -d qemu/build ]; then
		mkdir qemu/build
		cd qemu/build
		../configure --target-list=aarch64-softmmu --enable-opengl --enable-virglrenderer --enable-gtk --enable-kvm
		cd -
	fi
	cd qemu/build
	make -j 7
	cd -
}

function build_shim() {
	cd shim
	make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- VERBOSE=1 VENDOR_CERT_FILE=../_cache/uefi_keys/uefi-db.cer DEFAULT_LOADER='\\EFI\\xen-loader.efi'
	sbsign --key ../_cache/uefi_keys/uefi-db.key --cert ../_cache/uefi_keys/uefi-db.crt --output shimaa64.signed.efi shimaa64.efi
	sbverify --cert ../_cache/uefi_keys/uefi-db.crt shimaa64.signed.efi
	rm -rf ./gnu-efi/gnuefi/gnu-efi.pc
	cd -
}

function add_sign_with_sbat() {
    local efi_file_name="$1"
    local sbat_csv="${2:-../supporting/xen_sbat.csv}"
    local key_file="${3:-../_cache/uefi_keys/uefi-db.key}"
    local cert_file="${4:-../_cache/uefi_keys/uefi-db.crt}"

    local objdump_bin="${OBJDUMP:-aarch64-linux-gnu-objdump}"
    local objcopy_bin="${OBJCOPY:-aarch64-linux-gnu-objcopy}"

    echo "start add signature and sbat"
    local vma
    vma=$("$objdump_bin" -p "$efi_file_name" | awk '/SizeOfImage/ {print "0x" $2; exit}')
    if [ -z "$vma" ]; then
        echo "Error: failed to read SizeOfImage from $efi_file_name" >&2
        return 1
    fi

    "$objcopy_bin" \
        --add-section ".sbat=${sbat_csv}" \
        --set-section-flags ".sbat=contents,alloc,load,readonly,data" \
        --change-section-vma ".sbat=${vma}" \
        "$efi_file_name" "${efi_file_name}.sbat"

    sbsign --key "$key_file" --cert "$cert_file" --output "${efi_file_name}.signed" "${efi_file_name}.sbat"

    sbverify --cert "$cert_file" "${efi_file_name}.signed"
}

function build_uefi() {
	if [ $SOC_DEBUG -eq 1 ]; then
		EDK2_PATH=debug
	else
		EDK2_PATH=release
	fi

	cd edk2
	git submodule update --init
	make -C BaseTools
	source edksetup.sh
	export GCC5_AARCH64_PREFIX=aarch64-linux-gnu-
	build -a AARCH64 -t GCC5 -b DEBUG -p FakePkg/Fake.dsc #-v

	add_sign_with_sbat ./Build/Fake-AARCH64/DEBUG_GCC5/AARCH64/xen-loader.efi
	cd -
}

function build_teeos() {
	cd optee_os
	make CFG_ARM64_core=y CFG_TEE_BENCHMARK=n CFG_TEE_CORE_LOG_LEVEL=3 CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_core=aarch64-linux-gnu- CROSS_COMPILE_ta_arm32=arm-linux-gnueabihf- CROSS_COMPILE_ta_arm64=aarch64-linux-gnu- DEBUG=1 O=out/arm PLATFORM=fake
	cd -
}

# Root of Trust Public Key
function generate_rot_keys() {
	if [ ! -d _cache/rot_keys ]; then
		mkdir _cache/rot_keys
		cd _cache/rot_keys
		openssl genrsa -out rot_key.pem 2048
		openssl rsa -in rot_key.pem -pubout -outform DER 2>/dev/null | openssl dgst -sha256 -binary > rotpk_sha256.bin
		# show only
		openssl rsa -in rot_key.pem -pubout -outform DER 2>/dev/null | openssl dgst -sha256
		cd -

		if [ ! -d arm-trusted-firmware/build/fake/debug ]; then
			mkdir -p arm-trusted-firmware/build/fake/debug
		fi
		cp _cache/rot_keys/* arm-trusted-firmware/build/fake/debug/
	fi
}

function build_atf() {
	if [ $SOC_DEBUG -eq 1 ]; then
		ATF_PARA="DEBUG=1 -d"
	else
		ATF_PARA=
	fi
	UEFIF=../edk2/Build/Fake-AARCH64/DEBUG_GCC5/FV/FAKE_EFI.fd
	TEEP=../optee_os/out/arm/core

	cd arm-trusted-firmware/
	make O=build ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- PLAT=fake \
		MBEDTLS_DIR=../mbedtls TRUSTED_BOARD_BOOT=1 GENERATE_COT=1 DECRYPTION_SUPPORT=aes_gcm FW_ENC_STATUS=0 ENCRYPT_BL31=1 ENCRYPT_BL32=1 \
		BL32=$TEEP/tee-header_v2.bin BL32_EXTRA1=$TEEP/tee-pager_v2.bin BL32_EXTRA2=$TEEP/tee-pageable_v2.bin BL32_RAM_LOCATION=tdram SPD=opteed BL33=$UEFIF \
		all fip $ATF_PARA
	cd -
}

function build_bootrom() {
	arm-trusted-firmware/tools/fiptool/fiptool info arm-trusted-firmware/build/fake/$EDK2_PATH/fip.bin
	dd if=arm-trusted-firmware/build/fake/$EDK2_PATH/bl1.bin of=boot.rom bs=4096 conv=notrunc
	dd if=arm-trusted-firmware/build/fake/$EDK2_PATH/fip.bin of=boot.rom seek=64 bs=4096 conv=notrunc
}

function build_norflash() {
	if [ ! -f pflash.raw ]; then
		echo "create pflash file"
		dd if=/dev/zero of=./pflash.raw bs=1M count=16
	fi
}

function build_dtb() {
	rm -rf $MISC_PATH/baize.dtb
	dtc -I dts -O dtb -o $MISC_PATH/baize.dtb $MISC_PATH/baize.dts
	rm -rf $MISC_PATH/xen.dtb
	dtc -I dts -O dtb -o $MISC_PATH/xen.dtb $MISC_PATH/xen.dts
}

function generate_uefi_keys() {
	if [ ! -d _cache/uefi_keys ]; then
		mkdir _cache/uefi_keys
		cd _cache/uefi_keys
		openssl req -new -x509 -newkey rsa:2048 -subj "/CN=UEFI DB Key/" -keyout uefi-db.key -out uefi-db.crt -days 3650 -nodes -sha256
		openssl x509 -in uefi-db.crt -outform DER -out uefi-db.cer
		openssl req -new -x509 -newkey rsa:2048 -subj "/CN=UEFI KEY EXCHANGE Key/" -keyout uefi-kek.key -out uefi-kek.crt -days 3650 -nodes -sha256
		openssl x509 -in uefi-kek.crt -outform DER -out uefi-kek.cer
		openssl req -new -x509 -newkey rsa:2048 -subj "/CN=UEFI PLATFORM Key/" -keyout uefi-pk.key -out uefi-pk.crt -days 3650 -nodes -sha256
		openssl x509 -in uefi-pk.crt -outform DER -out uefi-pk.cer
		cd -
		if [ ! -d edk2/FakePkg/keys ]; then
			mkdir edk2/FakePkg/keys
		fi
		cp _cache/uefi_keys/*.cer edk2/FakePkg/keys/
	fi
}

function build_xen() {
	if [ ! -f xen-4.17/xen/.config ]; then
		cd xen-4.17/xen
		make XEN_TARGET_ARCH=arm64 distclean
		make XEN_TARGET_ARCH=arm64 fake_defconfig
		cd ..
		./configure XEN_TARGET_ARCH=arm64
		cd ..
	fi
	cd xen-4.17
	make dist-xen XEN_TARGET_ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- debug=y -j4
	cd -

	sbsign --key ./_cache/uefi_keys/uefi-db.key --cert ./_cache/uefi_keys/uefi-db.crt --output ./xen-4.17/dist/install/boot/xen.signed ./xen-4.17/dist/install/boot/xen
	sbverify --cert ./_cache/uefi_keys/uefi-db.crt ./xen-4.17/dist/install/boot/xen.signed
	sbverify --list ./xen-4.17/dist/install/boot/xen.signed
	#add_sign_with_sbat ./dist/install/boot/xen
}

BAREMETAL_FS=baremetal.rootfs
DOM0_FS=dom0.rootfs
DOMU_FS=domu.rootfs
DOMU_AND_FS=android.rootfs

function update_rootfs_for_baremetal() {
	loopdev=$(sudo losetup -f)
	echo $loopdev
	cd $MISC_PATH
	sudo losetup $loopdev ../$BAREMETAL_FS
	sudo partprobe $loopdev
	ls /dev/loop*
	# partition 1
	if [ ! -d $MP_DIR/p1 ]; then
		mkdir $MP_DIR/p1
	fi
	sudo mount $loopdev"p1" $MP_DIR/p1
	sudo cp *.dtb $MP_DIR/p1
	sudo cp startup.nsh $MP_DIR/p1
	sudo cp ../linux-4.14/build/arch/arm64/boot/Image $MP_DIR/p1
	ls $MP_DIR/p1
	sudo umount $MP_DIR/p1
	# partition 2
	if [ ! -d $MP_DIR/p2 ]; then
		mkdir $MP_DIR/p2
	fi
	sudo mount $loopdev"p2" $MP_DIR/p2
	sudo rm -rf $MP_DIR/p2/*
	sudo tar xf ../rootfs-hub/baremetal.tar.gz -C $MP_DIR/p2/
	ls $MP_DIR/p2
	sudo umount $MP_DIR/p2

	sudo losetup -d $loopdev
	cd -
}

function update_rootfs_for_dom0() {
	loopdev=$(losetup -f)
	echo $loopdev
	pushd .
	cd $MISC_PATH
	sudo losetup $loopdev ../$DOM0_FS
	sudo partprobe $loopdev
	ls /dev/loop*

	# partition 2
	rm -f rootfs.cpio
	gunzip -c ../rootfs-hub/fake-dom0-fake-arm64.cpio.gz > $MP_DIR/rootfs.cpio
	if [ ! -d $MP_DIR/p2 ]; then
		mkdir $MP_DIR/p2
	fi
	sudo mount $loopdev"p2" $MP_DIR/p2
	sudo rm -rf $MP_DIR/p2/*
	cd $MP_DIR/p2
	sudo cpio -idm < $MP_DIR/rootfs.cpio
	rm -f $MP_DIR/rootfs.cpio
	cd $MISC_PATH
	sudo mkdir $MP_DIR/p2/home/root/domu
	sudo cp start-*.sh $MP_DIR/p2/home/root/
	ls $MP_DIR/p2
	# install modules
	# install trusted app
	if [ -d ../app/trusted/optee_client/build ]; then
		# systemctl status tee-supplicant@teepriv0
		sudo cp ../app/trusted/optee_client/build/install/sbin/* $MP_DIR/p2/usr/sbin/
	fi
	sudo mkdir $MP_DIR/p2/lib/optee_armtz
	if [ -d ../app/trusted/optee_examples/out ]; then
		sudo cp ../app/trusted/optee_examples/out/ta/8aaaf200-2450-11e4-abe2-0002a5d5c51b.ta $MP_DIR/p2/lib/optee_armtz/
		sudo cp ../app/trusted/optee_examples/out/ca/optee_example_hello_world $MP_DIR/p2/home/root/
	fi

	sudo cp aa.sh $MP_DIR/p2/home/root/
	sudo mkdir -p $MP_DIR/p2/etc/apparmor.d
	sudo cp home.root.aa.sh $MP_DIR/p2/etc/apparmor.d/
	sudo apparmor_parser -Q -W -o home.root.aa.bin $MP_DIR/p2/etc/apparmor.d/home.root.aa.sh
	sudo mkdir -p $MP_DIR/p2/etc/apparmor/cache
	sudo cp home.root.aa.bin $MP_DIR/p2/etc/apparmor/cache/home.root.aa.bin
	# sudo cp load-apparmor-cache.sh $MP_DIR/p2/home/root/
	# updated from yocto
	# sudo sudo sed -i 's|^\(/dev/root[[:space:]]\+/[[:space:]]\+[^[:space:]]\+[[:space:]]\+\)defaults\b|\1ro|' $MP_DIR/p2/etc/fstab

	ls $MP_DIR/p2
	sudo umount $MP_DIR/p2

	# partition 3
        if [ ! -d $MP_DIR/p3 ]; then
                mkdir $MP_DIR/p3
        fi
        sudo mount $loopdev"p3" $MP_DIR/p3
	sudo mkdir -p $MP_DIR/p3/{etc,var,home,root,opt}/{upper,work}
	ls $MP_DIR/p3
	sudo umount $MP_DIR/p3

	# partition 1
	if [ ! -d $MP_DIR/p1 ]; then
		mkdir $MP_DIR/p1
	fi
	sudo mount $loopdev"p1" $MP_DIR/p1

	VERITYLOG=$(sudo veritysetup format --hash=sha256 --data-block-size=4096 --hash-block-size=4096 "${loopdev}p2" rootfs.verity.hash)
	printf '%s\n' "$VERITYLOG"
	ROOT_HASH=$(printf '%s\n' "$VERITYLOG" | awk -F': ' '/^Root hash:/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}')
	[ -n "$ROOT_HASH" ] || { echo "Error: failed to extract Root hash"; exit 1; }
	VERITYFILE="xen-dm.dts"
	cp xen.dts $VERITYFILE
	sed -i -E "/module-0[[:space:]]*\{/,/bootargs[[:space:]]*=/ {
  /bootargs[[:space:]]*=/ {
    s/(verity_root_hash=)[^[:space:]\"]*/\1${ROOT_HASH}/g;
    t;
    s/\"([^\"]*)\"[[:space:]]*;/\"\\1 verity_root_hash=${ROOT_HASH}\";/
  }
}" "$VERITYFILE"
	dtc -I dts -O dtb -o xen.dtb $VERITYFILE
	rm $VERITYFILE
	sudo rm -rf $MP_DIR/p1/*
	sudo cp *.dtb $MP_DIR/p1
	sudo mkdir $MP_DIR/p1/EFI
	sudo cp ../shim/shimaa64.signed.efi $MP_DIR/p1/EFI/shimaa64.efi
	sudo cp ../edk2/Build/Fake-AARCH64/DEBUG_GCC5/AARCH64/xen-loader.efi.signed $MP_DIR/p1/EFI/xen-loader.efi
	sudo cp ../xen-4.17/dist/install/boot/xen.signed $MP_DIR/p1/xen
	sudo cp xen.cfg $MP_DIR/p1/
	sudo cp startup-xen.nsh $MP_DIR/p1/startup.nsh
	sudo cp ../linux-4.14/build/arch/arm64/boot/Image.signed $MP_DIR/p1/Image
	sudo cp ../rtos/threadx/build/ports/cortex_a53/gnu/threadxen $MP_DIR/p1
	#sudo veritysetup format --hash=sha256 --data-block-size=4096 --hash-block-size=4096 $loopdev"p2" rootfs.verity.hash
	sudo cp rootfs.verity.hash $MP_DIR/p1/

	ls $MP_DIR/p1
	sudo umount $MP_DIR/p1

	sudo losetup -d $loopdev
	popd
}

function prepare_images() {
	if [ ! -f $BAREMETAL_FS ]; then
		dd if=/dev/zero of=$BAREMETAL_FS bs=1M count=300
		sgdisk -n 1:2048:204800 $BAREMETAL_FS
		sgdisk -n 2:206848:614366 $BAREMETAL_FS
		loopdev=$(sudo losetup -f)
		echo $loopdev
		sudo losetup $loopdev $BAREMETAL_FS
		sudo partprobe $loopdev
		sudo mkfs.fat $loopdev"p1"
		sudo mkfs.ext4 $loopdev"p2"
		sudo losetup -d $loopdev
	fi
	sgdisk -p $BAREMETAL_FS

	if [ ! -f $DOM0_FS ]; then
		dd if=/dev/zero of=$DOM0_FS bs=1M count=512
		sgdisk -n 1:2048:264191 -c 1:"kernel" $DOM0_FS
		sgdisk -n 2:264192:788479 -c 2:"rootfs" $DOM0_FS
		sgdisk -n 3:788480:985087 -c 3:"overlay" "$DOM0_FS"
		sgdisk -n 4:985088:1048542 -c 4:"persist" "$DOM0_FS"
		loopdev=$(sudo losetup -f)
		echo $loopdev
		sudo losetup $loopdev $DOM0_FS
		sudo partprobe $loopdev
		sudo mkfs.fat $loopdev"p1"
		sudo mkfs.ext4 -F -L "rootfs" $loopdev"p2"
		sudo mkfs.ext4 -F -L "overlay" $loopdev"p3"
		sudo mkfs.ext4 -F -L "persist" $loopdev"p4"
		sudo losetup -d $loopdev
	fi
	sgdisk -p $DOM0_FS

	if [ ! -f $DOMU_FS ]; then
		dd if=/dev/zero of=$DOMU_FS bs=1M count=1024
		sgdisk -n 1:2048:264191 $DOMU_FS
		sgdisk -n 2:264192:2097118 $DOMU_FS
		loopdev=$(sudo losetup -f)
		echo $loopdev
		sudo losetup $loopdev $DOMU_FS
		sudo partprobe $loopdev
		sudo mkfs.fat $loopdev"p1"
		sudo mkfs.ext4 $loopdev"p2"
		sudo losetup -d $loopdev
	fi
	sgdisk -p $DOMU_FS

	if [ ! -f $DOMU_AND_FS ]; then
		dd if=/dev/zero of=$DOMU_AND_FS bs=1G count=32
		sgdisk -n 1:2048:264191 $DOMU_AND_FS
		sgdisk -n 2:264192:526335 $DOMU_AND_FS # metadata, 128M
		sgdisk -n 3:526336:34080767 $DOMU_AND_FS # data, 16G
		sgdisk -n 4:34080768:0 $DOMU_AND_FS
		loopdev=$(sudo losetup -f)
		echo $loopdev
		sudo losetup $loopdev $DOMU_AND_FS
		sudo partprobe $loopdev
		sudo mkfs.fat $loopdev"p1"
		sudo mkfs.ext4 $loopdev"p2"
		sudo mkfs.ext4 $loopdev"p3"
		sudo mkfs.ext4 $loopdev"p4"
		sudo losetup -d $loopdev
	fi
	sgdisk -p $DOMU_AND_FS
}

function build_kernel() {
	if [ ! -d linux-4.14/build ]; then
		mkdir linux-4.14/build
		cd linux-4.14
		make ARCH=arm64 fake_defconfig O=build
		cd -
	fi
	cd linux-4.14
	cp ../rootfs-hub/initramfs.cpio.gz build/
	make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=build -j 2
	make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=build modules_install INSTALL_MOD_PATH=.
	cd -

	sbsign --key ./_cache/uefi_keys/uefi-db.key --cert ./_cache/uefi_keys/uefi-db.crt --output ./linux-4.14/build/arch/arm64/boot/Image.signed ./linux-4.14/build/arch/arm64/boot/Image
}

function update_rootfs_for_domu() {
	loopdev=$(sudo losetup -f)
	echo $loopdev
	pushd .
	cd $MISC_PATH
	sudo losetup $loopdev ../$DOMU_FS
	sudo partprobe $loopdev
	ls /dev/loop*
	# partition 1
	if [ ! -d $MP_DIR/p1 ]; then
		mkdir $MP_DIR/p1
	fi
	sudo mount $loopdev"p1" $MP_DIR/p1
	sudo cp *.dtb $MP_DIR/p1
	sudo cp ../domu-kernel/build/arch/arm64/boot/Image $MP_DIR/p1
	sudo cp ../domu-kernel/build/arch/arm64/boot/dts/fake/fake-domu.dtb $MP_DIR/p1
	sudo cp domu.cfg $MP_DIR/p1
	ls $MP_DIR/p1
	sudo umount $MP_DIR/p1
	# partition 2
	cd $MP_DIR
	rm -f rootfs.cpio
	gunzip -c $MISC_PATH/../rootfs-hub/baize-domu-fake-arm64.cpio.gz > rootfs.cpio
	if [ ! -d $MP_DIR/p2 ]; then
		mkdir $MP_DIR/p2
	fi
	sudo mount $loopdev"p2" $MP_DIR/p2
	sudo rm -rf $MP_DIR/p2/*
	cd $MP_DIR/p2
	sudo cpio -idm < ../rootfs.cpio
	rm -f ../rootfs.cpio
	cd ..
	ls $MP_DIR/p2
	sudo umount $MP_DIR/p2

	sudo losetup -d $loopdev
	popd
}

function build_domu_kernel() {
	if [ ! -d domu-kernel/build ]; then
		mkdir domu-kernel/build
		cd domu-kernel
		make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- domu_defconfig O=build
		cd -
	fi
	cd domu-kernel
	make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=build Image modules -j 4
	make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=build modules_install INSTALL_MOD_PATH=.
	make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=build dtbs fake/fake-domu.dtb
	cd -
}

EMMC_DEV=emmc.img
function prepare_misc() {
	if [ ! -f $EMMC_DEV ]; then
		dd if=/dev/zero of=$EMMC_DEV bs=1M count=64
		sudo mkfs.ext4 $EMMC_DEV
	fi
	sgdisk -p $EMMC_DEV
}

arch=$(uname -m)

function build_domu_rtos() {
	cd rtos/dtc
	make CC=aarch64-linux-gnu-gcc AR=aarch64-linux-gnu-ar libfdt V=1
	cd -

	cd rtos/libc
	cmake -Bbuild
	cmake --build ./build
	cd -

	cd rtos/app/rust
	#cargo clean
	cargo build --release --features "aes" --verbose
	cargo tree
	if [ "$arch" == "x86_64" ]; then
		cargo test --target x86_64-unknown-linux-gnu -- --nocapture
	elif [ "$arch" == "aarch64" ]; then
		echo "abandon rust!!!"
		#cargo test --target aarch64-unknown-linux-gnu -- --nocapture
	fi
	cd -

	cd rtos/threadx
	rm -rf build
	cmake -Bbuild -GNinja -DCMAKE_TOOLCHAIN_FILE=cmake/cortex_a53.cmake
	cmake --build ./build
	cd -
}

function build_domu_android() {
	pushd .
	cd android
	./build.sh b
	popd
}

function build_application() {
	cd ./app/trusted
	./build.sh
	cd -
}

function update_rootfs_for_android() {
	dtc -@ -I dts -O dtb -o $MISC_PATH/virtio-gpu.dtb $MISC_PATH/virtio-gpu.dts

	pushd .
	cd $MISC_PATH
	sudo losetup $loopdev ../$DOMU_AND_FS
	sudo partprobe $loopdev
	ls /dev/loop*
	# partition 1
	if [ ! -d $MP_DIR/p1 ]; then
		mkdir $MP_DIR/p1
	fi
	sudo mount $loopdev"p1" $MP_DIR/p1
	sudo cp android.cfg $MP_DIR/p1
	sudo cp ../rootfs-hub/android/Image $MP_DIR/p1
	sudo cp virtio-gpu.dtb $MP_DIR/p1
	ls $MP_DIR/p1
	sudo umount $MP_DIR/p1
	if [ ! -d $MP_DIR/p2 ]; then
		mkdir $MP_DIR/p2
	fi
	sudo mount $loopdev"p4" $MP_DIR/p2
	sudo rm -rf $MP_DIR/p2/*
	sudo cp ../rootfs-hub/android/ramdisk-v3.cpio $MP_DIR/p2
	sudo cp ../rootfs-hub/android/userdebug/*.img $MP_DIR/p2
	ls $MP_DIR/p2
	sudo mkfs.ext4 -F $loopdev"p2" # clear metadata
	sudo mkfs.ext4 -F $loopdev"p3" # clear data
	sudo umount $MP_DIR/p2

	sudo losetup -d $loopdev
	popd
}

function main() {
	echo "start building..."
	generate_rot_keys
	generate_uefi_keys

	build_board
	build_shim
	build_uefi
	build_teeos
	build_atf
	build_bootrom
	build_norflash
	build_dtb
	build_xen
	build_kernel
	prepare_images
	update_rootfs_for_baremetal

	build_domu_kernel
	build_domu_rtos
	build_domu_android

	build_application

	update_rootfs_for_dom0
	update_rootfs_for_domu
	update_rootfs_for_android

	prepare_misc
}

function clear_artifact() {
	rm -rf qemu/build
	rm -rf edk2/Build
	make -C edk2/BaseTools clean
	rm -rf edk2/Conf/BuildEnv.sh
	rm -rf edk2/Conf/build_rule.txt
	rm -rf edk2/Conf/target.txt
	rm -rf edk2/Conf/tools_def.txt
	rm -rf optee_os/out
	rm -rf arm-trusted-firmware/build
	rm -rf xen-4.17/dist
	rm -rf linux-4.14/build
	rm -rf domu-kernel/build

	rm -rf rtos/libc/build
	rm -rf rtos/app/rust/target
	rm -rf rtos/threadx/build
}

if [ $# -eq 0 ]; then
	main "@0"
elif [ "c" == $1 ]; then
	echo "clear artifact......"
	clear_artifact
else
	echo "input error!"
fi

