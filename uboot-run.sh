set -e

function build_uboot() {
	cd u-boot
	#make distclean
	if [ ! -d build ]; then
		mkdir build
		make ARCH=arm CROSS_COMPILE=aarch64-linux-gnu- O=build baize_defconfig
	fi
	# make menuconfig O=build
	# make savedefconfig O=build
	# mv build/defconfig configs/baize_defconfig
	make ARCH=arm CROSS_COMPILE=aarch64-linux-gnu- DEVICE_TREE=baize O=build -j2
	cd -
}

function build_dtb() {
        cd u-boot
        #make distclean
        if [ ! -d build ]; then
                mkdir build
                make ARCH=arm CROSS_COMPILE=aarch64-linux-gnu- O=build baize_defconfig
        fi
	# TODO: //
	#make ARCH=arm CROSS_COMPILE=aarch64-linux-gnu- DEVICE_TREE=baize O=build
	cd -
}

function generate_keys() {
	if [ ! -d _cache/fit_keys ]; then
		mkdir _cache/fit_keys
		cd _cache/fit_keys
		openssl genrsa -F4 -out fit-key.key 2048
		openssl req -batch -new -x509 -key fit-key.key -out fit-key.crt -days 3650
		cd -
	fi
}

function build_itb() {
	cd u-boot
	#./build/tools/mkimage -f ./board/baize/fit-image.its ./build/image.itb
	./build/tools/mkimage -f ./board/baize/fit-image.its -k ../_cache/fit_keys -K ./build/arch/arm/dts/baize.dtb -r ./build/image.itb
	./build/tools/dumpimage -l build/image.itb
	cd -
}

BAREMETAL_FS=baremetal.rootfs

function install_itb() {
	loopdev=$(losetup -f)
	echo $loopdev
	pushd .
	sudo losetup $loopdev ./$BAREMETAL_FS
	sudo partprobe $loopdev
	ls /dev/loop*
	# partition 1
	cd _cache/mount_points/
	if [ ! -d p1 ]; then
		mkdir p1
	fi
	sudo mount $loopdev"p1" p1
	sudo cp ../../u-boot/build/*.itb p1/
	ls p1

	sudo umount p1
	sudo losetup -d $loopdev
	popd
}

function check_dtb_signature() {
	if ! fdtget -l "u-boot/build/arch/arm/dts/baize.dtb" / | grep -q "signature"; then
		echo "Error: 'signature' node not found in DTB" >&2
    		exit 1
	fi
}

# all steps
generate_keys
build_dtb
build_itb
install_itb
build_uboot
check_dtb_signature

echo "running board..."

./qemu/build/qemu-system-aarch64 -machine baize \
	-nographic \
	-bios ./u-boot/build/u-boot.bin \
	-drive if=pflash,format=raw,index=0,file=./pflash.raw \
	-drive if=none,file=baremetal.rootfs,id=hd0 \
	-device virtio-blk-device,drive=hd0 \
	#-S -s

