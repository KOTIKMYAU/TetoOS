import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland

Item {
    id: powerRoot
    property bool menuOpen: false
    width: 28
    height: 24

    Rectangle {
        anchors.fill: parent
        radius: 8
        color: powerRoot.menuOpen ? "#f38ba8" : "#313244"

        Text {
            anchors.centerIn: parent
            text: "⏻"
            color: powerRoot.menuOpen ? "#1e1e2e" : "#f38ba8"
            font.family: "JetBrainsMono Nerd Font"
            font.bold: true
            font.pixelSize: 13
        }

        MouseArea {
            anchors.fill: parent
            onClicked: powerRoot.menuOpen = !powerRoot.menuOpen
        }
    }

    PanelWindow {
        visible: powerRoot.menuOpen
        anchors {
            top: true
            right: true
        }
        margins {
            top: 48
            right: 10
        }
        implicitWidth: 180
        implicitHeight: 126
        color: "transparent"
        focusable: true
        Keys.onEscapePressed: powerRoot.menuOpen = false

        Rectangle {
            anchors.fill: parent
            radius: 12
            color: "#f51e1e2e"
            border.color: "#33cdd6f4"
            border.width: 1

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 8
                spacing: 4

                Rectangle {
                    Layout.fillWidth: true
                    height: 32
                    radius: 8
                    color: m1.containsMouse ? "#313244" : "transparent"
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: 10
                        text: "  Блокировка"
                        color: "#cba6f7"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                    }
                    MouseArea {
                        id: m1
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: {
                            powerRoot.menuOpen = false
                            Hyprland.dispatch("exec hyprlock")
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    height: 32
                    radius: 8
                    color: m2.containsMouse ? "#313244" : "transparent"
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: 10
                        text: "  Перезагрузка"
                        color: "#f9e2af"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                    }
                    MouseArea {
                        id: m2
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: Hyprland.dispatch("exec systemctl reboot")
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    height: 32
                    radius: 8
                    color: m3.containsMouse ? "#f38ba8" : "transparent"
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: 10
                        text: "⏻  Выключить"
                        color: m3.containsMouse ? "#1e1e2e" : "#f38ba8"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                    }
                    MouseArea {
                        id: m3
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: Hyprland.dispatch("exec systemctl poweroff")
                    }
                }
            }
        }
    }
}
