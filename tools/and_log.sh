#!/bin/sh

#set -e

IMG=../android.rootfs

fdisk -l $IMG

parted $IMG print

loopdev=$(sudo losetup -f)
echo $loopdev

sudo losetup $loopdev $IMG
sudo partprobe $loopdev
ls /dev/loop*

mkdir -p _cache/mount_points/p1
sudo mount $loopdev"p3" ../_cache/mount_points/p1
ls ../_cache/mount_points/p1

echo "try to find logcat & tombstone"
sudo find ../_cache/mount_points/p1 -name "*logcat*"
sudo find ../_cache/mount_points/p1 -name "*tombstone*"

sudo rm -rf ../_cache/log/*
sudo cp -r ../_cache/mount_points/p1/tombstones ../_cache/log/
sudo cp -r ../_cache/mount_points/p1/system/dropbox ../_cache/log/
sudo cp -r ../_cache/mount_points/p1/anr ../_cache/log/
sudo cp -r ../_cache/mount_points/p1/misc/logd ../_cache/log/

# end
sudo umount ../_cache/mount_points/p1
sudo losetup -d $loopdev

sudo chown -R alix:alix ../_cache/log

