FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
# Patches are written against asteroid-btsyncd e14fbcd9a157f0988204e874b03f6f800f89d645
# and apply-checked in that order by .github/workflows/watch-bridge.yml.
SRC_URI:append = " file://asteroid-btsyncd-find-phone.patch file://asteroid-btsyncd-ssh-bridge.patch file://asteroid-btsyncd-ancs-call-actions.patch file://org.asteroidos.btsyncd.conf"

do_install:append() {
    install -d ${D}${sysconfdir}/dbus-1/system.d
    install -m 0644 ${WORKDIR}/org.asteroidos.btsyncd.conf ${D}${sysconfdir}/dbus-1/system.d/
}

FILES:${PN} += "${sysconfdir}/dbus-1/system.d/org.asteroidos.btsyncd.conf"
