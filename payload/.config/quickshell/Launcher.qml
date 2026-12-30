import QtQuick
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: win
    signal addAppImage()

    WlrLayershell.namespace: "quickshell-panel"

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

    property string query: ""
    property var results: []
    property int selected: 0

    function rebuild() {
        const all = DesktopEntries.applications.values
        const q = query.trim().toLowerCase()
        const out = []
        for (let i = 0; i < all.length; i++) {
            const e = all[i]
            if (!e || e.noDisplay)
                continue
            if (q === "") {
                out.push(e)
                continue
            }
            const name = (e.name || "").toLowerCase()
            const generic = (e.genericName || "").toLowerCase()
            const comment = (e.comment || "").toLowerCase()
            let hit = name.includes(q) || generic.includes(q) || comment.includes(q)
            if (!hit && e.keywords) {
                for (let k = 0; k < e.keywords.length; k++) {
                    if ((e.keywords[k] || "").toLowerCase().includes(q)) { hit = true; break }
                }
            }
            if (hit)
                out.push(e)
        }
        out.sort((a, b) => (a.name || "").localeCompare(b.name || ""))
        results = out
        selected = 0
    }

    function open() {
        search.text = ""
        query = ""
        selected = 0
        rebuild()
        visible = true
        Qt.callLater(() => search.forceActiveFocus())
    }


    function close() {
        visible = false
        results = []
    }

    function toggle() {
        if (visible) close()
        else open()
    }

    function move(delta) {
        if (results.length === 0)
            return
        selected = (selected + delta + results.length) % results.length
        list.positionViewAtIndex(selected, ListView.Contain)
    }

    function launchSelected() {
        if (selected >= 0 && selected < results.length)
            launch(results[selected])
    }

    function launch(entry) {
        if (!entry)
            return
        close()
        entry.execute()
    }


    Connections {
        target: DesktopEntries.applications
        function onValuesChanged() { if (win.visible) win.rebuild() }
    }

    /* затемнение фона */
    Rectangle {
        anchors.fill: parent
        color: "#4d000000"

        MouseArea {
            anchors.fill: parent
            onClicked: win.close()
        }
    }

    Rectangle {
        id: card
        anchors.verticalCenterOffset: 52 * (1 - win.cardProgress)
        opacity: win.cardProgress
        width: Math.min(672, parent.width - 32)
        height: Math.min(538, parent.height - 32)
        anchors.centerIn: parent
        radius: Theme.corner
        color: Theme.cardSolid
        border.width: 1
        border.color: Theme.borderStrong

        MouseArea { anchors.fill: parent }

        Column {
            anchors.fill: parent
            anchors.margins: 10
            spacing: 8

            Rectangle {
                id: titleBar
                width: parent.width
                height: 32
                radius: Theme.corner
                color: Theme.titleBar
                border.color: Theme.bevel

                Text {
                    anchors { left: parent.left; leftMargin: 10; verticalCenter: parent.verticalCenter }
                    text: "Поиск приложений"
                    font.family: Theme.font
                    font.pixelSize: 13
                    font.bold: true
                    color: Theme.fg
                }

                Rectangle {
                    anchors { right: parent.right; rightMargin: 36; verticalCenter: parent.verticalCenter }
                    width: 112; height: 22; radius: Theme.corner
                    color: addButton.containsMouse ? Theme.selected : Theme.raised
                    border.color: Theme.bevel
                    Text { anchors.centerIn: parent; text: "+ AppImage"; color: Theme.accent; font.family: Theme.font; font.pixelSize: 13; font.bold: true }
                    MouseArea {
                        id: addButton
                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: win.addAppImage()
                    }
                }
                Rectangle {
                    anchors { right: parent.right; rightMargin: 5; verticalCenter: parent.verticalCenter }
                    width: 25
                    height: 22
                    radius: Theme.corner
                    color: closeSearch.containsMouse ? Theme.selected : Theme.raised
                    border.color: Theme.bevel

                    Text {
                        anchors.centerIn: parent
                        text: "×"
                        color: Theme.fg
                        font.pixelSize: 16
                    }

                    MouseArea {
                        id: closeSearch
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: win.close()
                    }
                }
            }

            Rectangle {
                id: searchField
                width: parent.width
                height: 44
                radius: Theme.corner
                color: Theme.field
                border.width: 1
                border.color: search.activeFocus ? Theme.accent : Theme.hover

                Text {
                    id: searchIcon
                    anchors { left: parent.left; leftMargin: 13; verticalCenter: parent.verticalCenter }
                    text: ""
                    color: search.activeFocus ? Theme.accent : Theme.dim
                    font.family: Theme.font
                    font.pixelSize: 14
                }

                TextInput {
                    id: search
                    anchors { left: searchIcon.right; leftMargin: 10; right: resultCount.left; rightMargin: 10; verticalCenter: parent.verticalCenter }
                    height: parent.height
                    verticalAlignment: TextInput.AlignVCenter
                    color: Theme.fg
                    selectionColor: Theme.accent
                    selectedTextColor: Theme.bg
                    font.family: Theme.font
                    font.pixelSize: 15
                    clip: true
                    onTextChanged: {
                        win.query = text
                        win.rebuild()
                    }

                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Down) {
                            win.move(1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Up) {
                            win.move(-1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            win.launchSelected()
                            event.accepted = true
                        } else if (event.key === Qt.Key_Escape) {
                            win.close()
                            event.accepted = true
                        }
                    }
                }

                Text {
                    anchors { left: parent.left; leftMargin: 41; verticalCenter: parent.verticalCenter }
                    visible: search.text === ""
                    text: "Введите название…"
                    color: Theme.muted
                    font.family: Theme.font
                    font.pixelSize: 14
                }

                Text {
                    id: resultCount
                    anchors { right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                    text: win.results.length + ""
                    color: Theme.muted
                    font.family: Theme.font
                    font.pixelSize: 11
                    visible: win.results.length > 0
                }
            }

            ListView {
                id: list
                width: parent.width
                height: parent.height - titleBar.height - searchField.height - footer.height - parent.spacing * 3
                clip: true
                spacing: 2
                model: win.results
                boundsBehavior: Flickable.StopAtBounds

                delegate: Rectangle {
                    required property var modelData
                    required property int index

                    width: list.width
                    height: 46
                    radius: Theme.corner
                    color: index === win.selected ? Theme.selected : (rowMouse.containsMouse ? Theme.raised : "transparent")
                    border.width: index === win.selected ? 1 : 0
                    border.color: Theme.borderStrong

                    Rectangle {
                        anchors { left: parent.left; top: parent.top; bottom: parent.bottom; margins: 3 }
                        width: 2
                        visible: index === win.selected
                        color: Theme.accent
                    }

                    Image {
                        id: rowIcon
                        sourceSize: Qt.size(52, 52)
                        cache: false
                        anchors { left: parent.left; leftMargin: 11; verticalCenter: parent.verticalCenter }
                        width: 26; height: 26
                        source: !modelData.icon ? "" : modelData.icon.startsWith("/")
                            ? "file://" + modelData.icon
                            : Quickshell.iconPath(modelData.icon, "application-x-executable")
                        visible: source != "" && status === Image.Ready
                        fillMode: Image.PreserveAspectFit
                    }

                    Column {
                        anchors { left: rowIcon.right; leftMargin: 12; right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
                        spacing: 1

                        Text {
                            width: parent.width
                            text: modelData.name
                            color: index === win.selected ? Theme.fg : Theme.dim
                            font.family: Theme.font
                            font.pixelSize: 13
                            font.bold: index === win.selected
                            elide: Text.ElideRight
                        }

                        Text {
                            width: parent.width
                            text: modelData.comment || modelData.genericName || ""
                            visible: text !== ""
                            color: Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 11
                            elide: Text.ElideRight
                        }
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onEntered: win.selected = index
                        onClicked: win.launch(modelData)
                    }
                }
            }

            Rectangle {
                id: footer
                width: parent.width
                height: 26
                radius: Theme.corner
                color: Theme.field
                border.color: Theme.border

                Text {
                    anchors { left: parent.left; leftMargin: 9; verticalCenter: parent.verticalCenter }
                    text: win.results.length ? "↑↓ Выбор    Enter Открыть    Esc Закрыть" : "Ничего не найдено"
                    color: Theme.dim
                    font.family: Theme.font
                    font.pixelSize: 11
                }
            }
        }
    }
}
