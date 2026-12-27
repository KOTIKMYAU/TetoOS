import QtQuick
import Quickshell.Io
import Quickshell.Hyprland

Rectangle {
    id: volBox
    property int volume: 50
    property bool muted: false

    width: 72
    height: 24
    radius: 8
    color: "#313244"

    Process {
        id: volGet
        command: ["sh", "-c", "wpctl get-volume @DEFAULT_AUDIO_SINK@"]
        stdout: SplitParser {
            onRead: data => {
                let m = data.match(/Volume:\s+([0-9.]+)/)
                if (m) volBox.volume = Math.round(parseFloat(m[1]) * 100)
                volBox.muted = data.indexOf("[MUTED]") !== -1
            }
        }
        Component.onCompleted: running = true
    }

    Process {
        id: volSet
        property string arg: ""
        command: ["sh", "-c", "wpctl " + arg]
        onExited: volGet.running = true
    }

    Timer {
        interval: 1500
        running: true
        repeat: true
        onTriggered: volGet.running = true
    }

    Text {
        anchors.centerIn: parent
        text: volBox.muted ? " Mute" : (" " + volBox.volume + "%")
        color: volBox.muted ? "#f38ba8" : "#89dceb"
        font.family: "JetBrainsMono Nerd Font"
        font.bold: true
        font.pixelSize: 12
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: mouse => {
            if (mouse.button === Qt.LeftButton) {
                Hyprland.dispatch("exec pavucontrol")
            } else {
                volSet.arg = "set-mute @DEFAULT_AUDIO_SINK@ toggle"
                volSet.running = true
            }
        }
        onWheel: wheel => {
            volSet.arg = wheel.angleDelta.y > 0
                ? "set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ 5%+"
                : "set-volume @DEFAULT_AUDIO_SINK@ 5%-"
            volSet.running = true
        }
    }
}
