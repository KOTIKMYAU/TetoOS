import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

PanelWindow {
    id: win

    WlrLayershell.namespace: "desktop-calendar-menu"

    visible: false
    anchors { top: true }
    margins.top: 60
    implicitWidth: 520
    implicitHeight: content.implicitHeight + 36
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    HyprlandFocusGrab { windows: [win]; active: win.visible; onCleared: win.close() }
    color: "transparent"
    exclusiveZone: -1


    property int viewYear: 2000
    property int viewMonth: 0
    property int selDay: -1
    property var cells: []

    readonly property var monthNames: [
        "Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
        "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"
    ]
    readonly property var monthGenitive: [
        "января", "февраля", "марта", "апреля", "мая", "июня",
        "июля", "августа", "сентября", "октября", "ноября", "декабря"
    ]
    readonly property var weekDays: ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
    readonly property var weekDaysFull: [
        "понедельник", "вторник", "среда", "четверг", "пятница", "суббота", "воскресенье"
    ]

    function rebuild() {
        const first = new Date(viewYear, viewMonth, 1)
        const offset = (first.getDay() + 6) % 7
        const inMonth = new Date(viewYear, viewMonth + 1, 0).getDate()
        const prevMonth = new Date(viewYear, viewMonth, 0).getDate()
        const now = new Date()
        const out = []
        for (let i = 0; i < 42; i++) {
            let day = 0
            let current = true
            if (i < offset) {
                day = prevMonth - offset + 1 + i
                current = false
            } else if (i >= offset + inMonth) {
                day = i - (offset + inMonth) + 1
                current = false
            } else {
                day = i - offset + 1
            }
            out.push({
                day: day,
                current: current,
                today: current && day === now.getDate()
                       && viewMonth === now.getMonth() && viewYear === now.getFullYear()
            })
        }
        cells = out
    }

    function open() {
        const now = new Date()
        viewYear = now.getFullYear()
        viewMonth = now.getMonth()
        selDay = now.getDate()
        rebuild()
        visible = true
        Qt.callLater(() => card.forceActiveFocus())
    }
    function close() { visible = false }
    function toggle() { visible ? close() : open() }

    function shift(delta) {
        let m = viewMonth + delta
        let y = viewYear
        if (m < 0) { m = 11; y -= 1 }
        else if (m > 11) { m = 0; y += 1 }
        viewMonth = m
        viewYear = y
        selDay = -1
        rebuild()
    }

    function goToday() {
        const now = new Date()
        viewYear = now.getFullYear()
        viewMonth = now.getMonth()
        selDay = now.getDate()
        rebuild()
    }

    Rectangle {
        id: card
        anchors.fill: parent
        radius: 0
        color: Theme.cardSolid
        border.width: 1
        border.color: Theme.borderStrong
        focus: true
        Keys.onEscapePressed: win.close()

        MouseArea { anchors.fill: parent }

        Column {
            id: content
            anchors { left: parent.left; right: parent.right; top: parent.top }
            anchors.margins: 18
            spacing: 14

            /* ---------- Шапка ---------- */
            Row {
                width: parent.width
                height: 36

                Text {
                    text: win.monthNames[win.viewMonth] + " " + win.viewYear
                    color: Theme.fg
                    font.family: Theme.font
                    font.pixelSize: 18
                    font.bold: true
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item { width: parent.width - 330; height: 1 }

                Rectangle {
                    width: 36; height: 36; radius: Theme.corner
                    color: prevMouse.containsMouse ? Theme.hover : "#12ffffff"
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        anchors.centerIn: parent
                        text: "‹"
                        color: Theme.dim
                        font.family: Theme.font
                        font.pixelSize: 20
                    }
                    MouseArea {
                        id: prevMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: win.shift(-1)
                    }
                }

                Item { width: 8; height: 1 }

                Rectangle {
                    width: 36; height: 36; radius: Theme.corner
                    color: nextMouse.containsMouse ? Theme.hover : "#12ffffff"
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        anchors.centerIn: parent
                        text: "›"
                        color: Theme.dim
                        font.family: Theme.font
                        font.pixelSize: 20
                    }
                    MouseArea {
                        id: nextMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: win.shift(1)
                    }
                }

                Item { width: 8; height: 1 }

                Rectangle {
                    width: 90; height: 36; radius: Theme.corner
                    color: todayMouse.containsMouse ? Theme.hover : Theme.selected
                    border.width: 1
                    border.color: Theme.border
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        anchors.centerIn: parent
                        text: "Сегодня"
                        color: Theme.accent
                        font.family: Theme.font
                        font.pixelSize: 12
                        font.bold: true
                    }
                    MouseArea {
                        id: todayMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: win.goToday()
                    }
                }
            }

            /* ---------- Дни недели ---------- */
            Row {
                width: parent.width
                Repeater {
                    model: 7
                    delegate: Text {
                        required property int index
                        width: parent.width / 7
                        horizontalAlignment: Text.AlignHCenter
                        text: win.weekDays[index]
                        color: index >= 5 ? Theme.peach : Theme.muted
                        font.family: Theme.font
                        font.pixelSize: 12
                        font.bold: true
                    }
                }
            }

            /* ---------- Сетка ---------- */
            Grid {
                id: grid
                width: parent.width
                columns: 7
                rowSpacing: 3

                Repeater {
                    model: win.cells
                    delegate: Item {
                        required property var modelData
                        width: grid.width / 7
                        height: 48

                        readonly property bool isSel: modelData.current && modelData.day === win.selDay

                        Rectangle {
                            anchors.centerIn: parent
                            width: 42; height: 42; radius: Theme.corner
                            color: modelData.today ? Theme.accent
                                 : (isSel ? Theme.selected : "transparent")
                            border.width: isSel && !modelData.today ? 1 : 0
                            border.color: Theme.borderStrong

                            Text {
                                anchors.centerIn: parent
                                text: modelData.day
                                color: modelData.today ? Theme.bg
                                     : (modelData.current ? Theme.fg : "#55ffffff")
                                font.family: Theme.font
                                font.pixelSize: 15
                                font.bold: modelData.today || isSel
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                if (modelData.current)
                                    win.selDay = modelData.day
                            }
                        }
                    }
                }
            }

            /* ---------- Подвал ---------- */
            Rectangle {
                width: parent.width
                height: 1
                color: "#1affffff"
            }

            Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: {
                    const now = new Date()
                    const dow = (now.getDay() + 6) % 7
                    return "Сегодня — " + win.weekDaysFull[dow] + ", "
                         + now.getDate() + " " + win.monthGenitive[now.getMonth()]
                         + " " + now.getFullYear()
                }
                color: Theme.dim
                font.family: Theme.font
                font.pixelSize: 12
            }
        }
    }
}
