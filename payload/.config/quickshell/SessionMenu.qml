import QtQuick
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: win

    WlrLayershell.namespace: "quickshell-panel"

    property string armed: ""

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

    function open() { armed = ""; visible = true }
    function close() { visible = false; armed = "" }
    function toggle() { visible ? close() : open() }

    function run(command) {
        close()
        Quickshell.execDetached(command)
    }

    function arm(action) {
        if (armed === action) {
            armed = ""
            if (action === "poweroff")
                run(["systemctl", "poweroff"])
            else if (action === "reboot")
                run(["systemctl", "reboot"])
        } else {
            armed = action
            armTimer.restart()
        }
    }

    Timer {
        id: armTimer
        interval: 4000
        onTriggered: win.armed = ""
    }

    Rectangle {
        anchors.fill: parent
        color: "#73000000"

        MouseArea {
            anchors.fill: parent
            onClicked: win.close()
        }
    }

    Rectangle {
        id: card
        anchors.verticalCenterOffset: 52 * (1 - win.cardProgress)
        opacity: win.cardProgress
        width: 680
        anchors.centerIn: parent
        height: content.implicitHeight + 40
        radius: Theme.corner
        color: Theme.cardSolid
        border.width: 1
        border.color: Theme.borderStrong
        focus: true
        Keys.onEscapePressed: win.close()

        MouseArea { anchors.fill: parent }

        Column {
            id: content
            anchors { left: parent.left; right: parent.right; top: parent.top }
            anchors.margins: 20
            spacing: 16

            Row {
                width: parent.width

                Text {
                    text: "Завершение работы"
                    color: Theme.fg
                    font.family: Theme.font
                    font.pixelSize: 17
                    font.bold: true
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item { width: parent.width - 220; height: 1 }

                Rectangle {
                    width: 34; height: 34; radius: Theme.corner
                    color: closeMouse.containsMouse ? Theme.selected : Theme.raised
                    Text {
                        anchors.centerIn: parent
                        text: "✕"
                        color: Theme.red
                        font.family: Theme.font
                        font.pixelSize: 14
                    }
                    MouseArea {
                        id: closeMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: win.close()
                    }
                }
            }

            Grid {
                width: parent.width
                columns: 3
                spacing: 14

                Repeater {
                    model: [
                        { key: "lock",     icon: "", label: "Блокировка", color: Theme.green },
                        { key: "suspend",  icon: "", label: "Сон",         color: Theme.yellow },
                        { key: "logout",   icon: "", label: "Выход",       color: Theme.peach },
                        { key: "reboot",   icon: "", label: "Перезагрузка", color: Theme.sky },
                        { key: "poweroff", icon: "", label: "Выключение",  color: Theme.red },
                        { key: "cancel",   icon: "", label: "Отмена",      color: Theme.dim }
                    ]

                    delegate: Rectangle {
                        id: tile
                        required property var modelData

                        width: (content.width - 28) / 3
                        height: 150
                        radius: Theme.corner
                        readonly property bool isArmed: win.armed === modelData.key
                        color: isArmed ? Qt.alpha(Theme.red, 0.24) : (tileMouse.containsMouse ? Theme.hover : Theme.raised)
                        border.width: 1
                        border.color: isArmed ? Qt.alpha(Theme.red, 0.67) : Theme.border

                        Column {
                            anchors.centerIn: parent
                            spacing: 10

                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.icon
                                color: modelData.color
                                font.family: Theme.font
                                font.pixelSize: 32
                            }

                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: tile.isArmed ? "Точно?" : modelData.label
                                color: tile.isArmed ? Theme.red : Theme.dim
                                font.family: Theme.font
                                font.pixelSize: 14
                                font.bold: tile.isArmed
                            }
                        }

                        MouseArea {
                            id: tileMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            onClicked: {
                                const key = modelData.key
                                if (key === "lock")
                                    win.run(["hyprlock"])
                                else if (key === "suspend")
                                    win.run(["systemctl", "suspend"])
                                else if (key === "logout")
                                    win.run(["hyprctl", "dispatch", "exit"])
                                else if (key === "reboot" || key === "poweroff")
                                    win.arm(key)
                                else
                                    win.close()
                            }
                        }
                    }
                }
            }
        }
    }
}
