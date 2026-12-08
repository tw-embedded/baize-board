#!/bin/sh

#set -e

MP_DIR="$(pwd)/../_cache/mount_points"

if [ $# -ne 1 ] ; then
	echo please input the loop id!!!
	exit
fi

sudo umount $MP_DIR/p1 $MP_DIR/p2 $MP_DIR/p3

loopdev="/dev/loop"$1
echo remove $loopdev
sudo losetup -d $loopdev

