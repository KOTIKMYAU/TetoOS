import QtQuick
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: overlay

    WlrLayershell.namespace: "quickshell-screen-translation"
    WlrLayershell.layer: WlrLayer.Overlay
    anchors { top: true; left: true }
    exclusiveZone: -1
    focusable: false
    color: "transparent"
    visible: false

    property int selectionX: 0
    property int selectionY: 0
    property int selectionHeight: 0

    implicitWidth: Math.min(480, (screen?.width ?? 500) - 16)
    implicitHeight: Math.min(Math.ceil(translated.paintedHeight) + 32, Math.floor((screen?.height ?? 600) / 2))
    margins {
        left: Math.max(8, Math.min(overlay.selectionX, (overlay.screen?.width ?? 500) - overlay.implicitWidth - 8))
        top: {
            const above = overlay.selectionY - overlay.implicitHeight - 8
            const below = overlay.selectionY + overlay.selectionHeight + 8
            return above >= 8 ? above : Math.max(8, Math.min(below, (overlay.screen?.height ?? 600) - overlay.implicitHeight - 8))
        }
    }

    function show(output, x, y, height, message) {
        const monitor = Quickshell.screens.find(screen => screen.name === output)
        if (monitor) overlay.screen = monitor
        selectionX = Number(x)
        selectionY = Number(y)
        selectionHeight = Number(height)
        translated.text = message
        visible = true
        hideTimer.restart()
    }

    Timer {
        id: hideTimer
        interval: 18000
        onTriggered: overlay.visible = false
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.cardSolid
        radius: Theme.corner
        border.color: Theme.borderStrong

        Flickable {
            anchors.fill: parent
            anchors.margins: 16
            clip: true
            contentHeight: translated.paintedHeight
            flickableDirection: Flickable.VerticalFlick

            Text {
                id: translated
                width: parent.width
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                color: Theme.fg
                font.family: Theme.font
                font.pixelSize: 16
            }
        }
    }
}
