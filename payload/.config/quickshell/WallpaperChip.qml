import QtQuick
import QtQuick.Controls

Button {
    id: chip
    property bool chosen: false
    property string glyph: ""
    implicitHeight: 38
    implicitWidth: label.implicitWidth+30
    padding: 0
    hoverEnabled: true
    background: Rectangle {
        radius: 11
        color: chip.chosen ? Theme.accent : chip.hovered || chip.visualFocus ? Theme.hover : "transparent"
        Behavior on color { ColorAnimation { duration: 130 } }
    }
    contentItem: Item {
        Row {
            id: label
            anchors.centerIn: parent
            spacing: chip.text && chip.glyph ? 8 : 0
            Text { text: chip.glyph; font.family: Theme.font; font.pixelSize: 16; color: caption.color; anchors.verticalCenter: parent.verticalCenter }
            Text { id: caption; text: chip.text; font.pixelSize: 14; font.weight: Font.DemiBold; color: chip.chosen ? Theme.bg : Theme.fg; anchors.verticalCenter: parent.verticalCenter }
        }
    }
}
