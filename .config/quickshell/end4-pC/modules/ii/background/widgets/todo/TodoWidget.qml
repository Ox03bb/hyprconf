import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQml.Models
import Qt.labs.settings
import qs
import qs.services
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets
import qs.modules.common.widgets.widgetCanvas
import qs.modules.ii.background.widgets

AbstractBackgroundWidget {
    id: root
    configEntryName: "todo"
    hoverEnabled: true

    readonly property real cardWidth: 276
    readonly property real cardHeight: 120
    readonly property real cardSpacing: 12

    // ── Resizing (driven by the ResizeHandler at the bottom of this file) ──
    readonly property real minWidth: 220
    readonly property real minHeight: 180
    readonly property real maxWidth: 640
    readonly property real maxHeight: 900

    // Live values while dragging (-1 = not resizing). The saved size lives in the config entry.
    property real liveWidth: -1
    property real liveHeight: -1
    property real resizeStartHeight: -1

    // Overlay surfaces should remain fully opaque even when the active theme
    // defines translucent container colors.
    function solidColor(value) {
        return Qt.rgba(value.r, value.g, value.b, 1.0)
    }

    function savedSize(key, fallback) {
        const v = root.configEntry ? root.configEntry[key] : undefined
        return (v === undefined || v === null || v <= 0) ? fallback : v
    }

    readonly property real widgetWidth: liveWidth >= 0 ? liveWidth : savedSize("width", cardWidth)
    readonly property real widgetHeight: liveHeight >= 0 ? liveHeight : savedSize("height", cardHeight * 2 + cardSpacing)

    implicitWidth: root.widgetWidth
    implicitHeight: root.widgetHeight

    property string mode: "list" // "list" | "edit"
    property string editingText: ""
    property int editingIndex: -1 // -1 = new task, >= 0 = editing an existing task
    property string editingLabel: ""
    property string editingOriginalText: ""
    property string selectedLabel: "All"
    property string pendingRemoveLabel: ""
    property var labels: []
    property var taskLabels: ({})

    // Label metadata is persisted by this widget; Todo's service API remains unchanged.
    // Existing tasks expose no stable ID, so their content is used as the association key.
    Settings {
        id: labelSettings
        category: "end4-todo-widget-labels"
        property string labelsJson: "[]"
        property string taskLabelsJson: "{}"
    }

    Component.onCompleted: {
        try { root.labels = JSON.parse(labelSettings.labelsJson) } catch (e) { root.labels = [] }
        try { root.taskLabels = JSON.parse(labelSettings.taskLabelsJson) } catch (e) { root.taskLabels = ({}) }
        if (!Array.isArray(root.labels)) root.labels = []
        if (!root.taskLabels || typeof root.taskLabels !== "object") root.taskLabels = ({})

        // Migrate associations saved by earlier versions to canonical task keys.
        const migratedTaskLabels = ({})
        for (const oldKey in root.taskLabels) {
            const normalizedKey = root.taskKey(oldKey)
            if (normalizedKey.length)
                migratedTaskLabels[normalizedKey] = root.taskLabels[oldKey]
        }
        root.taskLabels = migratedTaskLabels

        if (root.labels.indexOf(root.selectedLabel) < 0 && root.selectedLabel !== "All")
            root.selectedLabel = "All"
        root.persistLabels()
    }

    // Use one canonical key everywhere. Todo may normalize whitespace when it
    // stores a task, so raw TextArea text is not always an exact key match.
    function taskKey(content) {
        return String(content === undefined || content === null ? "" : content)
            .replace(/\r\n?/g, "\n")
            .split("\n").map(line => line.trim()).join("\n")
            .trim()
    }

    function persistLabels() {
        labelSettings.labelsJson = JSON.stringify(root.labels)
        labelSettings.taskLabelsJson = JSON.stringify(root.taskLabels)
        labelSettings.sync()
    }

    function labelForTask(content) {
        return root.taskLabels[root.taskKey(content)] || ""
    }

    function taskMatches(task) {
        return root.selectedLabel === "All" || root.labelForTask(task.content) === root.selectedLabel
    }

    function createLabel(name) {
        const value = String(name || "").trim()
        if (!value.length) return
        if (root.labels.indexOf(value) < 0) {
            root.labels = root.labels.concat([value])
            persistLabels()
        }
        root.selectedLabel = value
        root.editingLabel = value
    }

    // Removing a label also clears it from every task, so no stale associations
    // remain in the widget's local settings.
    function requestRemoveLabel(name) {
        const value = String(name || "")
        if (!value.length) return
        root.pendingRemoveLabel = value
        removeLabelDialog.open()
    }

    function removeLabel(name) {
        const value = String(name || "")
        if (!value.length) return

        root.labels = root.labels.filter(label => label !== value)
        const updatedTaskLabels = ({})
        for (const key in root.taskLabels) {
            if (root.taskLabels[key] !== value)
                updatedTaskLabels[key] = root.taskLabels[key]
        }
        root.taskLabels = updatedTaskLabels

        if (root.selectedLabel === value)
            root.selectedLabel = "All"
        if (root.editingLabel === value)
            root.editingLabel = ""

        root.persistLabels()
    }

    onModeChanged: {
        GlobalStates.desktopWidgetKeyboardFocus = (mode === "edit")
        if (mode === "edit") {
            Qt.callLater(() => {
                editTextArea.forceActiveFocus()
                editTextArea.cursorPosition = editTextArea.length
            })
        }
    }

    function toggleFlip() { cardWrapper.flip() }

    function openNewTask() {
        root.editingIndex = -1
        root.editingText = ""
        root.editingOriginalText = ""
        root.editingLabel = root.selectedLabel === "All" ? "" : root.selectedLabel
        // TextArea user input breaks a declarative text binding. Set it explicitly
        // every time the editor is opened so it never retains a previous task.
        editTextArea.text = ""
        toggleFlip()
    }

    function openEditTask(index, text) {
        root.editingIndex = index
        root.editingText = String(text || "")
        root.editingOriginalText = String(text || "")
        root.editingLabel = root.labelForTask(text)
        // Always load the selected task into the editor explicitly.
        editTextArea.text = String(text || "")
        toggleFlip()
    }

    function saveAndBack() {
        // Read from the editor itself: editingText can be stale if the TextArea
        // has not propagated its latest change yet (for example after focus moves
        // to the label selector or save control).
        const text = String(editTextArea.text || "").trim()
        if (text.length === 0) {
            toggleFlip()
            return
        }

        const previousText = root.editingOriginalText
        const previousKey = root.taskKey(previousText)
        const currentKey = root.taskKey(text)
        const taskIndex = root.editingIndex

        if (taskIndex >= 0) {
            // Replace edited tasks instead of calling Todo.editTask(). This
            // avoids the existing edit path that fails to persist the change.
            // The replacement is a fresh task, so it is appended to the list.
            Todo.deleteItem(taskIndex)
            Todo.addTask(text)
        } else {
            Todo.addTask(text)
        }

        // Move the label association if the task text changed.
        const updatedTaskLabels = Object.assign({}, root.taskLabels)
        if (previousKey.length && previousKey !== currentKey)
            delete updatedTaskLabels[previousKey]

        if (root.editingLabel.length > 0)
            updatedTaskLabels[currentKey] = root.editingLabel
        else
            delete updatedTaskLabels[currentKey]

        root.taskLabels = updatedTaskLabels
        root.editingText = text
        root.editingOriginalText = text
        root.persistLabels()

        // Reset the editor state only after the Todo operation succeeds.
        root.editingIndex = -1
        toggleFlip()
    }

    FlipCard {
        id: cardWrapper
        anchors.fill: parent
        onFlipped: root.mode = (root.mode === "list" ? "edit" : "list")

        WidgetCard {
            id: contentRect
            anchors.fill: parent
            widget: root

            // ───────────────────────── List ─────────────────────────
            ColumnLayout {
                id: listPage
                anchors { fill: parent; margins: 12 }
                spacing: 10
                visible: root.mode === "list"

                // Visual model: lets rows be re-ordered live while dragging.
                // The real order is only committed to Todo on drop.
                DelegateModel {
                    id: visualModel
                    model: Todo.list

                    delegate: DropArea {
                        id: delegateRoot

                        required property var modelData
                        required property int index // position in Todo.list (does not change while dragging)
                        readonly property int visualIndex: DelegateModel.itemsIndex // position on screen

                        readonly property real rowHeight: 55
                        readonly property real rowGap: 6
                        readonly property bool matchesFilter: root.taskMatches(modelData)

                        width: todoListView.width
                        height: matchesFilter ? rowHeight + rowGap : 0
                        visible: matchesFilter
                        z: taskCard.dragging ? 2 : 1

                        onEntered: drag => {
                            const from = drag.source.visualIndex
                            const to = delegateRoot.visualIndex
                            if (from !== to)
                                visualModel.items.move(from, to)
                        }

                        SwipeDelegate {
                            id: taskCard

                            readonly property bool dragging: handleArea.drag.active
                            readonly property int visualIndex: delegateRoot.visualIndex

                            x: 0
                            width: delegateRoot.width
                            height: delegateRoot.rowHeight
                            anchors.verticalCenter: parent.verticalCenter
                            padding: 0
                            background: null
                            clip: true

                            // Release the vertical anchor while dragging so the card can move freely
                            states: State {
                                when: taskCard.dragging
                                AnchorChanges { target: taskCard; anchors.verticalCenter: undefined }
                            }

                            Drag.active: taskCard.dragging
                            Drag.source: taskCard
                            Drag.hotSpot.x: width / 2
                            Drag.hotSpot.y: height / 2

                            scale: dragging ? 1.03 : 1
                            Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                            // Colours follow the on-screen position so they keep alternating after a re-order
                            property color bg: {
                                const cyclePos = delegateRoot.visualIndex % 3
                                if (cyclePos === 0) return Appearance.colors.colTertiary
                                if (cyclePos === 1) return Appearance.colors.colSecondary
                                return Appearance.colors.colPrimary
                            }
                            property color fg: {
                                const cyclePos = delegateRoot.visualIndex % 3
                                if (cyclePos === 0) return Appearance.colors.colOnTertiary
                                if (cyclePos === 1) return Appearance.colors.colOnSecondary
                                return Appearance.colors.colOnPrimary
                            }

                            // Click anywhere on the row (except handle / checkbox) to edit
                            onClicked: {
                                if (taskCard.swipe.position !== 0)
                                    taskCard.swipe.close()
                                else
                                    root.openEditTask(delegateRoot.index, delegateRoot.modelData.content)
                            }

                            HoverHandler { cursorShape: Qt.PointingHandCursor }

                            contentItem: Rectangle {
                                radius: Appearance.rounding.normal
                                color: taskCard.bg
                                width: parent.width - Math.abs(taskCard.swipe.position) * 6
                                opacity: delegateRoot.modelData.done ? 0.6 : 1

                                RowLayout {
                                    anchors {
                                        left: parent.left; right: parent.right
                                        verticalCenter: parent.verticalCenter
                                        leftMargin: 2; rightMargin: 12
                                    }
                                    spacing: 4

                                    // Drag handle
                                    Item {
                                        Layout.preferredWidth: 22
                                        Layout.preferredHeight: 40

                                        MaterialSymbol {
                                            anchors.centerIn: parent
                                            text: "drag_indicator"
                                            iconSize: Appearance.font.pixelSize.larger
                                            color: taskCard.fg
                                            opacity: 0.7
                                        }

                                        MouseArea {
                                            id: handleArea
                                            anchors.fill: parent
                                            cursorShape: drag.active ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                                            drag.target: taskCard
                                            drag.axis: Drag.YAxis
                                            enabled: root.selectedLabel === "All"
                                            drag.minimumY: -delegateRoot.y
                                            drag.maximumY: todoListView.contentHeight - delegateRoot.y - taskCard.height

                                            onReleased: {
                                                // Commit the new order once, on drop
                                                if (delegateRoot.index !== delegateRoot.visualIndex)
                                                    Todo.moveTask(delegateRoot.index, delegateRoot.visualIndex)
                                            }
                                        }
                                    }

                                    // Done checkbox
                                    Rectangle {
                                        Layout.preferredWidth: 26
                                        Layout.preferredHeight: 26
                                        radius: Appearance.rounding.full
                                        color: delegateRoot.modelData.done
                                            ? ColorUtils.transparentize(taskCard.fg, 0.8)
                                            : "transparent"
                                        border.width: 2
                                        border.color: taskCard.fg

                                        MaterialSymbol {
                                            anchors.centerIn: parent
                                            visible: delegateRoot.modelData.done
                                            text: "check"
                                            iconSize: Appearance.font.pixelSize.normal
                                            color: taskCard.fg
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                if (delegateRoot.modelData.done)
                                                    Todo.markUnfinished(delegateRoot.index)
                                                else
                                                    Todo.markDone(delegateRoot.index)
                                            }
                                        }
                                    }

                                    StyledText {
                                        Layout.fillWidth: true
                                        Layout.leftMargin: 2
                                        color: taskCard.fg
                                        text: delegateRoot.modelData.content
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                        font.strikeout: delegateRoot.modelData.done
                                    }

                                    Rectangle {
                                        visible: root.labelForTask(delegateRoot.modelData.content).length > 0
                                        Layout.maximumWidth: 76
                                        Layout.preferredWidth: 68
                                        Layout.preferredHeight: 22
                                        radius: Appearance.rounding.full
                                        color: ColorUtils.transparentize(taskCard.fg, 0.82)
                                        StyledText {
                                            id: labelText
                                            anchors.centerIn: parent
                                            width: parent.width - 8
                                            text: root.labelForTask(delegateRoot.modelData.content)
                                            color: taskCard.fg
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                            horizontalAlignment: Text.AlignHCenter
                                            verticalAlignment: Text.AlignVCenter
                                            font.pixelSize: Appearance.font.pixelSize.small
                                        }
                                    }
                                }
                            }

                            swipe.right: Rectangle {
                                width: 64
                                anchors.right: parent.right
                                height: parent.height
                                radius: Appearance.rounding.normal
                                color: Appearance.colors.colError

                                MaterialSymbol {
                                    anchors.centerIn: parent
                                    text: "delete"
                                    iconSize: Appearance.font.pixelSize.larger
                                    color: Appearance.colors.colOnError
                                }

                                SwipeDelegate.onClicked: {
                                    delete root.taskLabels[root.taskKey(delegateRoot.modelData.content)]
                                    root.taskLabels = Object.assign({}, root.taskLabels)
                                    root.persistLabels()
                                    Todo.deleteItem(delegateRoot.index)
                                }
                            }
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 4

                    StyledText {
                        Layout.topMargin: -4
                        Layout.leftMargin: 8
                        font.pixelSize: Appearance.font.pixelSize.huge
                        font.weight: Font.Medium
                        color: Appearance.colors.colOnPrimaryContainer
                        text: "To-Do"
                    }
                    Item { Layout.fillWidth: true }

                    ToolbarPairedFab {
                        Layout.rightMargin: 4
                        Layout.alignment: Qt.AlignVCenter
                        baseSize: 38
                        iconText: "add"
                        onClicked: root.openNewTask()
                    }
                }

                // Horizontal label filters. Label creation is available from the task editor.
                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 34
                    spacing: 6

                    Flickable {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 32
                        clip: true
                        contentWidth: filterLabelsRow.implicitWidth
                        contentHeight: height
                        boundsBehavior: Flickable.StopAtBounds

                        Row {
                            id: filterLabelsRow
                            spacing: 6
                            height: parent.height

                            Repeater {
                                model: ["All"].concat(root.labels)
                                delegate: Rectangle {
                                    required property string modelData
                                    property bool selected: root.selectedLabel === modelData
                                    width: filterLabelContent.implicitWidth + 18
                                    height: 28
                                    radius: Appearance.rounding.full
                                    color: selected ? Appearance.colors.colSecondaryContainer : Appearance.colors.colSurfaceContainer
                                    border.width: selected ? 1 : 0
                                    border.color: Appearance.colors.colOutline

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.selectedLabel = parent.modelData
                                    }

                                    Row {
                                        id: filterLabelContent
                                        anchors.centerIn: parent
                                        spacing: 5

                                        StyledText {
                                            id: filterLabelText
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: parent.parent.modelData
                                            color: parent.parent.selected ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurface
                                            font.pixelSize: Appearance.font.pixelSize.small
                                        }

                                        Item {
                                            visible: parent.parent.modelData !== "All"
                                            width: visible ? 14 : 0
                                            height: 18
                                            anchors.verticalCenter: parent.verticalCenter

                                            MaterialSymbol {
                                                anchors.centerIn: parent
                                                text: "close"
                                                iconSize: Appearance.font.pixelSize.small
                                                color: filterLabelText.color
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.requestRemoveLabel(filterLabelContent.parent.modelData)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                }

                StyledListView {
                    id: todoListView
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 0 // row gaps are part of each delegate so drop targets are contiguous
                    model: visualModel

                    displaced: Transition {
                        NumberAnimation { properties: "y"; duration: 150; easing.type: Easing.OutCubic }
                    }
                }
            }

            // ───────────────────────── Edit ─────────────────────────
            ColumnLayout {
                id: editPage
                anchors { fill: parent; margins: 12 }
                spacing: 10
                visible: root.mode === "edit"

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 4

                    Rectangle {
                        radius: Appearance.rounding.full
                        color: "transparent"
                        implicitWidth: 28; implicitHeight: 28
                        MaterialSymbol {
                            anchors.centerIn: parent
                            iconSize: Appearance.font.pixelSize.normal
                            text: "arrow_back"
                            color: Appearance.colors.colOnPrimaryContainer
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.toggleFlip()
                        }
                    }

                    StyledText {
                        Layout.leftMargin: 4
                        font.pixelSize: Appearance.font.pixelSize.larger
                        font.weight: Font.Medium
                        color: Appearance.colors.colOnPrimaryContainer
                        text: root.editingIndex >= 0 ? "Edit task" : "New task"
                    }

                    Item { Layout.fillWidth: true }

                    ToolbarPairedFab {
                        Layout.rightMargin: 4
                        Layout.alignment: Qt.AlignVCenter
                        baseSize: 38
                        iconText: "save"
                        onClicked: root.saveAndBack()
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    radius: Appearance.rounding.normal
                    color: Appearance.colors.colSurfaceContainerLow

                    TextArea {
                        id: editTextArea
                        ContextMenu.menu: StyledTextEditMenu { editor: editTextArea }
                        anchors.fill: parent
                        anchors.margins: 8
                        wrapMode: TextArea.Wrap
                        placeholderText: "Type your task..."
                        color: Appearance.colors.colOnLayer0
                        background: null
                        onTextChanged: root.editingText = text

                        // Enter = save, Shift+Enter = newline, Esc = cancel
                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                root.toggleFlip()
                                event.accepted = true
                            } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                                       && !(event.modifiers & Qt.ShiftModifier)) {
                                root.saveAndBack()
                                event.accepted = true
                            }
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    StyledText {
                        text: "Label"
                        color: Appearance.colors.colOnPrimaryContainer
                    }
                    ComboBox {
                        id: labelComboBox
                        Layout.fillWidth: true
                        model: ["No label"].concat(root.labels)
                        currentIndex: Math.max(0, root.labels.indexOf(root.editingLabel) + 1)
                        onActivated: index => root.editingLabel = index === 0 ? "" : root.labels[index - 1]

                        contentItem: StyledText {
                            leftPadding: 12
                            rightPadding: labelComboBox.indicator.width + 12
                            text: labelComboBox.displayText
                            color: Appearance.colors.colOnSurface
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                        }

                        indicator: MaterialSymbol {
                            x: labelComboBox.width - width - 10
                            anchors.verticalCenter: parent.verticalCenter
                            text: labelComboBox.popup.visible ? "keyboard_arrow_up" : "keyboard_arrow_down"
                            iconSize: Appearance.font.pixelSize.larger
                            color: Appearance.colors.colOnSurfaceVariant
                        }

                        background: Rectangle {
                            radius: Appearance.rounding.normal
                            color: root.solidColor(Appearance.colors.colSurfaceContainerHigh)
                            border.width: labelComboBox.activeFocus ? 1 : 0
                            border.color: Appearance.colors.colPrimary
                        }

                        popup: Popup {
                            y: labelComboBox.height + 4
                            width: labelComboBox.width
                            padding: 4
                            implicitHeight: Math.min(contentItem.implicitHeight + padding * 2, 220)
                            closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

                            contentItem: ListView {
                                clip: true
                                implicitHeight: contentHeight
                                model: labelComboBox.delegateModel
                                currentIndex: labelComboBox.highlightedIndex
                                boundsBehavior: Flickable.StopAtBounds

                                delegate: ItemDelegate {
                                    required property int index
                                    required property string modelData
                                    width: labelComboBox.width - 8
                                    height: 38
                                    highlighted: labelComboBox.highlightedIndex === index
                                    onClicked: {
                                        labelComboBox.currentIndex = index
                                        root.editingLabel = index === 0 ? "" : root.labels[index - 1]
                                        labelComboBox.popup.close()
                                    }
                                    contentItem: StyledText {
                                        text: modelData
                                        color: highlighted ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurface
                                        verticalAlignment: Text.AlignVCenter
                                        leftPadding: 10
                                    }
                                    background: Rectangle {
                                        radius: Appearance.rounding.small
                                        color: highlighted ? root.solidColor(Appearance.colors.colSecondaryContainer) : "transparent"
                                    }
                                }
                            }

                            background: Rectangle {
                                radius: Appearance.rounding.normal
                                color: root.solidColor(Appearance.colors.colSurfaceContainerHigh)
                                border.width: 1
                                border.color: Appearance.colors.colOutlineVariant
                            }
                        }
                    }
                    ToolbarPairedFab {
                        baseSize: 32
                        iconText: "add"
                        onClicked: createLabelDialog.open()
                    }
                }
            }
        }
    }

    Dialog {
        id: createLabelDialog
        modal: true
        title: ""
        padding: 16
        width: Math.min(root.width - 32, 300)
        x: (root.width - width) / 2
        y: (root.height - height) / 2
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onOpened: newLabelField.forceActiveFocus()
        onAccepted: {
            root.createLabel(newLabelField.text)
            newLabelField.clear()
        }
        onRejected: newLabelField.clear()

        contentItem: ColumnLayout {
            spacing: 14

            StyledText {
                Layout.fillWidth: true
                text: "Create label"
                color: Appearance.colors.colOnSurface
                font.pixelSize: Appearance.font.pixelSize.larger
                font.weight: Font.Medium
            }

            TextField {
                id: newLabelField
                Layout.fillWidth: true
                placeholderText: "Label name"
                selectByMouse: true
                color: Appearance.colors.colOnSurface
                placeholderTextColor: Appearance.colors.colOnSurfaceVariant
                selectionColor: Appearance.colors.colPrimary
                selectedTextColor: Appearance.colors.colOnPrimary
                onAccepted: createLabelDialog.accept()
                background: Rectangle {
                    radius: Appearance.rounding.normal
                    color: root.solidColor(Appearance.colors.colSurfaceContainerHigh)
                    border.width: newLabelField.activeFocus ? 1 : 0
                    border.color: Appearance.colors.colPrimary
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Item { Layout.fillWidth: true }

                Rectangle {
                    implicitWidth: cancelText.implicitWidth + 24
                    implicitHeight: 34
                    radius: Appearance.rounding.full
                    color: root.solidColor(Appearance.colors.colSurfaceContainerHigh)
                    StyledText {
                        id: cancelText
                        anchors.centerIn: parent
                        text: "Cancel"
                        color: Appearance.colors.colOnSurface
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: createLabelDialog.reject()
                    }
                }

                Rectangle {
                    implicitWidth: createText.implicitWidth + 24
                    implicitHeight: 34
                    radius: Appearance.rounding.full
                    color: Appearance.colors.colPrimary
                    StyledText {
                        id: createText
                        anchors.centerIn: parent
                        text: "Create"
                        color: Appearance.colors.colOnPrimary
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: createLabelDialog.accept()
                    }
                }
            }
        }

        background: Rectangle {
            radius: Appearance.rounding.normal
            color: root.solidColor(Appearance.colors.colSurfaceContainerHigh)
            border.width: 1
            border.color: Appearance.colors.colOutline
        }
    }

    Dialog {
        id: removeLabelDialog
        modal: true
        title: ""
        padding: 16
        width: Math.min(root.width - 32, 310)
        x: (root.width - width) / 2
        y: (root.height - height) / 2
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        onAccepted: {
            root.removeLabel(root.pendingRemoveLabel)
            root.pendingRemoveLabel = ""
        }
        onRejected: root.pendingRemoveLabel = ""

        contentItem: ColumnLayout {
            spacing: 12

            StyledText {
                Layout.fillWidth: true
                text: "Remove label?"
                color: Appearance.colors.colOnSurface
                font.pixelSize: Appearance.font.pixelSize.larger
                font.weight: Font.Medium
            }

            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: 'Are you sure you want to remove "' + root.pendingRemoveLabel + '"? Tasks assigned to this label will become unlabeled.'
                color: Appearance.colors.colOnSurfaceVariant
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Item { Layout.fillWidth: true }

                Rectangle {
                    implicitWidth: removeCancelText.implicitWidth + 24
                    implicitHeight: 34
                    radius: Appearance.rounding.full
                    color: root.solidColor(Appearance.colors.colSurfaceContainerHigh)
                    StyledText {
                        id: removeCancelText
                        anchors.centerIn: parent
                        text: "Cancel"
                        color: Appearance.colors.colOnSurface
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: removeLabelDialog.reject()
                    }
                }

                Rectangle {
                    implicitWidth: removeConfirmText.implicitWidth + 24
                    implicitHeight: 34
                    radius: Appearance.rounding.full
                    color: Appearance.colors.colError
                    StyledText {
                        id: removeConfirmText
                        anchors.centerIn: parent
                        text: "Remove"
                        color: Appearance.colors.colOnError
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: removeLabelDialog.accept()
                    }
                }
            }
        }

        background: Rectangle {
            radius: Appearance.rounding.normal
            color: root.solidColor(Appearance.colors.colSurfaceContainerHigh)
            border.width: 1
            border.color: Appearance.colors.colOutline
        }
    }

    ResizeHandler {
        anchorItem: cardWrapper
        hoverActive: root.containsMouse
        locked: Config.options.background.widgetsLocked
        currentWidth: root.widgetWidth
        resizeMode: "diagonal"

        onResizedXY: (dx, dy, startWidth) => {
            if (root.resizeStartHeight < 0)
                root.resizeStartHeight = root.widgetHeight
            root.liveWidth = Math.round(Math.max(root.minWidth, Math.min(root.maxWidth, startWidth + dx)))
            root.liveHeight = Math.round(Math.max(root.minHeight, Math.min(root.maxHeight, root.resizeStartHeight + dy)))
        }

        onResizeFinished: {
            root.resizeStartHeight = -1
            if (root.liveWidth < 0) return
            const entry = root.configEntry
            // Needs `width` and `height` in the "todo" config entry (see Config.qml).
            // Without them the size is simply kept for this session.
            if (entry && entry.width !== undefined && entry.height !== undefined) {
                entry.width = root.liveWidth
                entry.height = root.liveHeight
                root.liveWidth = -1
                root.liveHeight = -1
            }
        }
    }
}
