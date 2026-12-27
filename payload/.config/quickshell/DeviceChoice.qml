import "."
import QtQuick

Rectangle {
    id: choice
    property string icon: ""
    required property string title
    property string sub: ""
    property string action: "›"
    property bool picked: false
    signal clicked()
    signal toggle()
    property bool switchable: false
    width: parent.width; height: sub ? 62 : 44
    color: area.containsMouse ? Theme.hover : Theme.raised
    border.color: picked ? Theme.accent : Theme.border
    DeviceCaption { x: 14; anchors.verticalCenter: parent.verticalCenter; font.family: Theme.font; font.pixelSize: 19; color: Theme.accent; text: choice.icon }
    Column {
        x: choice.icon ? 48 : 14; width: parent.width-x-70; anchors.verticalCenter: parent.verticalCenter; spacing: 3
        DeviceCaption { width: parent.width; text: choice.title; font.pixelSize: 14; font.bold: true; color: Theme.fg }
        DeviceCaption { width: parent.width; visible: !!choice.sub; text: choice.sub }
    }
    MouseArea { id: area; anchors.fill: parent; cursorShape: Qt.PointingHandCursor; hoverEnabled: true; onClicked: choice.clicked() }
    DeviceCaption { visible: !choice.switchable; text: choice.action; anchors.right: parent.right; anchors.rightMargin: 16; anchors.verticalCenter: parent.verticalCenter; font.pixelSize: 20; color: Theme.accent }
    Rectangle {
        visible: choice.switchable
        width: 40; height: 22; radius: 11; anchors.right: parent.right; anchors.rightMargin: 14; anchors.verticalCenter: parent.verticalCenter
        color: choice.picked ? Theme.accent : Theme.muted
        Rectangle { x: choice.picked ? 21 : 3; y: 3; width: 16; height: 16; radius: 8; color: Theme.bg; Behavior on x { NumberAnimation { duration: 120 } } }
        MouseArea { anchors.fill: parent;  cursorShape: Qt.PointingHandCursor; onClicked: choice.toggle() }
    }
}
