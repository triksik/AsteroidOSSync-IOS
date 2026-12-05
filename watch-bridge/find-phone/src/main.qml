// SPDX-License-Identifier: GPL-3.0-or-later

import QtQuick
import org.asteroid.controls
import org.asteroid.sync.watchbridge 1.0

Application {
    id: app

    centerColor: "#176b83"
    outerColor: "#082c3b"

    Label {
        anchors.centerIn: parent
        anchors.margins: 12
        width: parent.width - 24
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        text: PhoneFinder.status
        font.pixelSize: 24
    }

    Component.onCompleted: PhoneFinder.findPhone()
}
