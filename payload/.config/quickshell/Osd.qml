import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

PanelWindow {
    id: osd

    WlrLayershell.namespace: "quickshell-osd"

    property string icon: ""
    property string label: ""
    property int value: 0
    property bool hasBar: true
    property bool compact: false
    property color accent: Theme.accent

    visible: false
    anchors { bottom: true }
    margins { bottom: 64 }
    implicitWidth: compact ? 174 : 340
    implicitHeight: compact ? 40 : 96
    color: "transparent"
    exclusiveZone: -1
    focusable: false

    property string layoutCode: ""

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "activelayout")
                osd.showLayout(event.data.slice(event.data.indexOf(",") + 1).trim())
        }
    }

    function showLayout(name) {
        const lang = name.toLowerCase()
        const ru = lang.startsWith("russian") || lang === "ru" || lang.startsWith("рус")
        const en = lang.startsWith("english") || lang === "us" || lang.startsWith("англ")
        if (ru || en)
            show("", ru ? "Русский" : "English", 0, false, true, ru ? "RU" : "EN")
    }

    function show(icon, label, value, hasBar, compact, code) {
        osd.layoutCode = code || ""
        osd.icon = icon
        osd.label = label
        osd.value = Math.max(0, Math.min(100, Math.round(value)))
        osd.hasBar = hasBar !== false
        osd.compact = compact === true
        osd.visible = true
        hideTimer.interval = osd.compact ? 1200 : 1600
        hideTimer.restart()
    }

    function hide() { visible = false }

    Timer {
        id: hideTimer
        interval: 1600
        onTriggered: osd.hide()
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.corner
        color: Theme.cardSolid
        border.width: 1
        border.color: Theme.borderStrong

        Column {
            anchors.centerIn: parent
            width: parent.width - (osd.compact ? 24 : 40)
            spacing: 10

            Row {
                width: parent.width
                spacing: 10

                Text {
                    text: osd.icon
                    color: osd.accent
                    font.family: Theme.font
                    font.pixelSize: 18
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: osd.label
                    color: Theme.fg
                    font.family: Theme.font
                    font.pixelSize: 13
                    font.bold: true
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item { width: osd.compact ? 0 : parent.width - 190; height: 1; visible: !osd.compact }

                Text {
                    text: osd.layoutCode || (osd.hasBar ? osd.value + "%" : (osd.value === 0 ? "выкл" : "вкл"))
                    color: osd.hasBar ? Theme.dim : Theme.muted
                    font.family: Theme.font
                    font.pixelSize: 12
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Rectangle {
                width: parent.width
                height: 8
                radius: 4
                color: Theme.hover
                visible: osd.hasBar

                Rectangle {
                    width: parent.width * osd.value / 100
                    height: parent.height
                    radius: 4
                    color: osd.accent
                    Behavior on width { NumberAnimation { duration: 110; easing.type: Easing.OutCubic } }
                }
            }
        }
    }
}
