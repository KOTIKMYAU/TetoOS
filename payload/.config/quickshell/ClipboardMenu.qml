import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

PanelWindow {
    id: win

    WlrLayershell.namespace: "quickshell-panel"

    property string query: ""
    property var entries: []
    property int selected: 0

    visible: false
    property real cardProgress: 0
    onVisibleChanged: {
        if (visible) cardEntrance.restart()
        else { cardEntrance.stop(); cardProgress = 0 }
    }
    NumberAnimation {
        id: cardEntrance
        target: win; property: "cardProgress"
        from: 0; to: 1; duration: 230; easing.type: Easing.OutCubic
    }
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    exclusiveZone: -1
    focusable: true

    function open() {
        query = ""
        selected = 0
        visible = true
        listProc.running = true
        Qt.callLater(() => search.forceActiveFocus())
    }

    function close() { visible = false; entries = [] }
    function toggle() { visible ? close() : open() }

    function filtered() {
        const q = query.trim().toLowerCase()
        if (q === "")
            return entries
        return entries.filter(e => e.preview.toLowerCase().includes(q))
    }

    function move(delta) {
        const n = filtered().length
        if (n === 0)
            return
        selected = (selected + delta + n) % n
    }

    function activate(index) {
        const items = filtered()
        if (index < 0 || index >= items.length)
            return
        copyProc.command = ["sh", "-c", "cliphist decode " + items[index].id + " | wl-copy"]
        copyProc.running = true
        close()
    }

    Process {
        id: listProc
        property var pending: []
        command: ["cliphist", "list"]
        stdout: SplitParser {
            onRead: line => {
                const text = line.trim()
                if (text === "")
                    return
                const tab = text.indexOf("\t")
                const id = tab >= 0 ? text.substring(0, tab) : text
                const preview = tab >= 0 ? text.substring(tab + 1) : ""
                listProc.pending.push({
                    id: id,
                    preview: preview !== "" ? preview : "(изображение)"
                })
            }
        }
        onExited: {
            win.entries = win.visible ? pending : []
            pending = []
            win.selected = 0
        }
    }

    Process { id: copyProc }
    Process {
        id: wipeProc
        command: ["cliphist", "wipe"]
        onExited: listProc.running = true
    }
    Process {
        id: deleteProc
    }

    Rectangle {
        anchors.fill: parent
        color: "#66000000"

        MouseArea {
            anchors.fill: parent
            onClicked: win.close()
        }
    }

    Rectangle {
        id: card
        anchors.verticalCenterOffset: 52 * (1 - win.cardProgress)
        opacity: win.cardProgress
        width: 720
        height: 560
        anchors.centerIn: parent
        radius: Theme.corner
        color: Theme.cardSolid
        border.width: 1
        border.color: Theme.borderStrong
        focus: true
        Keys.onEscapePressed: win.close()

        MouseArea { anchors.fill: parent }

        Column {
            anchors.fill: parent
            anchors.margins: 16
            spacing: 12

            Row {
                width: parent.width
                spacing: 10

                Rectangle {
                    width: parent.width - 110
                    height: 42
                    radius: Theme.corner
                    color: Theme.raised
                    border.width: 1
                    border.color: search.activeFocus ? Theme.accent : Theme.hover

                    Text {
                        id: icon
                        anchors { left: parent.left; leftMargin: 12; verticalCenter: parent.verticalCenter }
                        text: ""
                        color: search.activeFocus ? Theme.accent : Theme.dim
                        font.family: Theme.font
                        font.pixelSize: 14
                    }

                    TextInput {
                        id: search
                        anchors { left: icon.right; leftMargin: 10; right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                        height: parent.height
                        verticalAlignment: TextInput.AlignVCenter
                        color: Theme.fg
                        selectionColor: Theme.accent
                        selectedTextColor: Theme.bg
                        font.family: Theme.font
                        font.pixelSize: 14
                        clip: true
                        onTextChanged: {
                            win.query = text
                            win.selected = 0
                        }

                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Down) {
                                win.move(1); event.accepted = true
                            } else if (event.key === Qt.Key_Up) {
                                win.move(-1); event.accepted = true
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                win.activate(win.selected); event.accepted = true
                            } else if (event.key === Qt.Key_Escape) {
                                win.close(); event.accepted = true
                            } else if (event.key === Qt.Key_Delete && (event.modifiers & Qt.ControlModifier)) {
                                const items = win.filtered()
                                if (win.selected < items.length) {
                                    deleteProc.command = ["cliphist", "delete", items[win.selected].id]
                                    deleteProc.running = true
                                    listProc.running = true
                                }
                                event.accepted = true
                            }
                        }
                    }

                    Text {
                        anchors { left: icon.right; leftMargin: 10; verticalCenter: parent.verticalCenter }
                        visible: search.text === ""
                        text: "Поиск в истории буфера…"
                        color: Theme.muted
                        font.family: Theme.font
                        font.pixelSize: 14
                    }
                }

                Rectangle {
                    width: 96
                    height: 42
                    radius: Theme.corner
                    color: wipeMouse.containsMouse ? Theme.selected : Theme.raised

                    Text {
                        anchors.centerIn: parent
                        text: "Очистить"
                        color: Theme.red
                        font.family: Theme.font
                        font.pixelSize: 12
                    }

                    MouseArea {
                        id: wipeMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: {
                            wipeProc.running = true
                            win.close()
                        }
                    }
                }
            }

            ListView {
                id: list
                width: parent.width
                height: parent.height - 54
                clip: true
                spacing: 2
                model: win.filtered()
                boundsBehavior: Flickable.StopAtBounds

                delegate: Rectangle {
                    required property var modelData
                    required property int index

                    width: list.width
                    height: 44
                    radius: Theme.corner
                    color: index === win.selected ? Theme.selected : (rowMouse.containsMouse ? Theme.raised : "transparent")
                    border.width: index === win.selected ? 1 : 0
                    border.color: Theme.border

                    Text {
                        anchors { left: parent.left; leftMargin: 12; right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                        text: modelData.preview.replace(/\s+/g, " ")
                        color: index === win.selected ? Theme.fg : Theme.dim
                        font.family: Theme.font
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onEntered: win.selected = index
                        onClicked: win.activate(index)
                    }
                }
            }

            Text {
                width: parent.width
                visible: win.filtered().length === 0
                text: "История пуста"
                color: Theme.muted
                font.family: Theme.font
                font.pixelSize: 13
                horizontalAlignment: Text.AlignHCenter
            }
        }
    }
}
