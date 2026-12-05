SUMMARY = "AsteroidOS launcher action to find the connected iPhone"
HOMEPAGE = "https://github.com/triksik/AsteroidOSSync-IOS"
LICENSE = "GPL-3.0-or-later"
LIC_FILES_CHKSUM = "file://src/main.cpp;beginline=1;endline=1;md5=c7b1c4aa6da6e09357a0c4ef85a8817e"

SRC_URI = "git://github.com/triksik/AsteroidOSSync-IOS.git;protocol=https;branch=ios-port;destsuffix=git"
SRCREV = "b1c7579b921b825cb464626c9ae4f9bf8d9c1a6f"
PV = "1.0+git"

S = "${WORKDIR}/git/watch-bridge/find-phone"

require asteroid-app.inc

RDEPENDS:${PN} += "asteroid-btsyncd"
