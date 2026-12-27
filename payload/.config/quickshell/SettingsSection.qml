import QtQuick

Rectangle {
    id: section
    required property string heading
    required property string glyph
    property string detail: ""
    default property alias controls: stack.data
    width: parent.width
    implicitHeight: stack.y + stack.implicitHeight + 16
    radius: 15
    color: Qt.alpha(Theme.fg,0.036)
    border.color: Qt.alpha(Theme.fg,0.095)
    Rectangle {
        x: 16; y: 14; width: 34; height: 34; radius: 11
        color: Qt.alpha(Theme.accent,0.13)
        Text { anchors.centerIn: parent; font.family: Theme.font; font.pixelSize: 18; color: Theme.accent; text: section.glyph }
    }
    Text {
        x: 62; y: 14; height: 34; width: parent.width-84-summary.width
        verticalAlignment: Text.AlignVCenter; elide: Text.ElideRight
        text: section.heading; color: Theme.fg; font.pixelSize: 16; font.weight: Font.DemiBold
    }
    Text {
        id: summary
        anchors.right: parent.right; anchors.rightMargin: 18; y: 14; height: 34
        verticalAlignment: Text.AlignVCenter; color: Theme.accent; text: section.detail
        font.pixelSize: 14; font.weight: Font.DemiBold
    }
    Column { id: stack; x: 16; y: 59; width: parent.width-32; spacing: 8 }
}
