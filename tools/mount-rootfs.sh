#!/bin/sh

set -e

MP_DIR="$(pwd)/../_cache/mount_points"

loopdev=$(losetup -f)
echo $loopdev

sudo losetup $loopdev ../dom0.rootfs
sudo partprobe $loopdev
ls /dev/loop*

sudo mount $loopdev"p1" $MP_DIR/p1
sudo mount $loopdev"p2" $MP_DIR/p2

#sudo cp baize.dtb $MP_DIR/p1
#sudo cp startup.nsh $MP_DIR/p1

#sudo umount $MP_DIR/p1 $MP_DIR/p2
#sudo losetup -d $loopdev

