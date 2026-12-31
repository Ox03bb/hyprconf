import QtQuick
import qs.modules.ii.background.widgets
import Wird

AbstractBackgroundWidget {
    id: root

    configEntryName: "wird"
    visibleWhenLocked: false
    implicitWidth: wirdView.implicitWidth
    implicitHeight: wirdView.implicitHeight
    draggable: false

    WirdView {
        id: wirdView
        anchors.fill: parent
    }

    MouseArea {
        id: dragHandle
        visible: root.placementStrategy === "free"
        width: 20
        height: 56
        anchors.right: parent.right
        anchors.rightMargin: 4
        anchors.verticalCenter: parent.verticalCenter
        z: 10
        acceptedButtons: Qt.LeftButton
        cursorShape: Qt.SizeAllCursor
        drag.target: root
        onReleased: {
            root.targetX = root.x
            root.targetY = root.y
            root.configEntry.x = root.targetX
            root.configEntry.y = root.targetY
        }

        Rectangle {
            anchors.fill: parent
            radius: 10
            color: Theme.accent
            opacity: 0.85
            Text {
                anchors.centerIn: parent
                text: "⋮"
                color: Theme.accentText
                font.pixelSize: 24
            }
        }
    }
}
