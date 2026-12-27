import QtQuick
import QtQuick.Controls

Switch {
    id: toggle
    width: parent.width
    height: 56
    padding: 0
    background: Rectangle {
        radius: 12
        color: toggle.hovered ? Theme.hover : Theme.raised
        border.color: toggle.visualFocus ? Theme.accent : "transparent"
    }
    contentItem: Text {
        leftPadding: 16; rightPadding: 76
        text: toggle.text; color: Theme.fg; font.pixelSize: 15
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
    indicator: Rectangle {
        x: toggle.width-width-16; y: (toggle.height-height)/2
        width: 46; height: 26; radius: 13
        color: toggle.checked ? Theme.accent : Qt.alpha(Theme.fg,0.25)
        Behavior on color { ColorAnimation { duration: 150 } }
        Rectangle {
            x: 4+20*toggle.visualPosition; y: 4
            width: 18; height: 18; radius: 9
            color: toggle.checked ? Theme.cardSolid : Theme.fg
            Behavior on x { enabled: !toggle.down; NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        }
    }
}
