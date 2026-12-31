import QtQuick
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.background.widgets
import WirdClient as WirdClientModule
import WirdUI as WirdUIModule

AbstractBackgroundWidget {
    id: root

    configEntryName: "wird"
    visibleWhenLocked: false
    hoverEnabled: true

    // "<rows>x<columns>"; the grid itself is defined in WirdUI's SizeModes.
    property string sizeMode: WirdUIModule.SizeModes.sanitize(root.configEntry.sizeMode)
    property string dragStartMode: ""
    implicitWidth: WirdUIModule.SizeModes.widthFor(sizeMode)
    implicitHeight: WirdUIModule.SizeModes.heightFor(sizeMode)

    WirdClientModule.WirdClient {
        id: client
        Component.onCompleted: start()
    }

    WirdUIModule.WirdWidget {
        anchors.fill: parent
        sizeMode: root.sizeMode

        store: client.progress
        settings: client.settings
        quran: client.quran
        reminder: client.reminder
        backendClient: client

        connected: client.connected
        loading: client.loading
        error: client.error

        resourcePrefix: "qrc:/qt/qml/WirdUI"
    }

    ResizeHandler {
        anchorItem: root
        hoverActive: root.containsMouse
        locked: Config.options.background.widgetsLocked
        currentWidth: root.implicitWidth
        resizeMode: "diagonal"
        onResizedXY: (dx, dy, startWidth) => {
            if (root.dragStartMode === "")
                root.dragStartMode = root.sizeMode
            root.sizeMode = WirdUIModule.SizeModes.modeForDrag(root.dragStartMode, dx, dy)
        }
        onResizeFinished: {
            root.configEntry.sizeMode = root.sizeMode
            root.dragStartMode = ""
        }
    }
}
