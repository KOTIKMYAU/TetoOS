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
        leftPadding: btn.width < 50 ? 0 : 14; rightPadding: btn.width < 50 ? 0 : 12
        horizontalAlignment: btn.width < 50 ? Text.AlignHCenter : Text.AlignLeft
    }
    background: Rectangle {
        radius: 10
        color: btn.down || btn.selected ? Theme.selected : btn.hovered ? Theme.hover : Qt.alpha(Theme.fg,0.058)
        border.color: btn.visualFocus ? Theme.accent : Qt.alpha(Theme.fg,0.065)
        Behavior on color { ColorAnimation { duration: 110 } }
    }
}
