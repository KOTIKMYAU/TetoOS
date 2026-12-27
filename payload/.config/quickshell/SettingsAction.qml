import QtQuick
import QtQuick.Controls

Button {
    id: btn
    property bool selected: false
    width: parent.width
    height: 42
    opacity: enabled ? 1 : 0.6
    contentItem: Text {
        text: btn.text; textFormat: Text.PlainText
        color: btn.selected ? Theme.accent : Theme.fg
        font.pixelSize: 15; font.bold: btn.selected
        elide: Text.ElideRight; verticalAlignment: Text.AlignVCenter
        leftPadding: 8
    }
    background: Rectangle { radius: 8; color: btn.down || btn.selected ? Theme.selected : btn.hovered ? Theme.hover : Theme.raised }
}
