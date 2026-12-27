import QtQuick

Rectangle {
    id: root

    property string icon: ""
    property string title: ""
    property string subtitle: ""
    property bool active: false
    property bool available: true

    signal activated()

    implicitWidth: 255
    implicitHeight: 86
    radius: Theme.corner
    opacity: available ? 1.0 : 0.48
    color: active ? Theme.selected : Theme.cardSolid
    border.width: 1
    border.color: active ? Theme.borderStrong : Theme.border

    Rectangle {
        width: 40
        height: 40
        radius: Theme.corner
        anchors.left: parent.left
        anchors.leftMargin: 14
        anchors.verticalCenter: parent.verticalCenter
        color: root.active ? Theme.titleBar : Theme.field
        border.width: 1
        border.color: root.active ? Theme.borderStrong : Theme.raised

        Text {
            anchors.centerIn: parent
            text: root.icon
            color: root.active ? Theme.accent : Theme.muted
            font.family: Theme.font
            font.pixelSize: 18
        }
    }

    Column {
        anchors.left: parent.left
        anchors.leftMargin: 66
        anchors.right: parent.right
        anchors.rightMargin: 14
        anchors.verticalCenter: parent.verticalCenter
        spacing: 1

        Text {
            width: parent.width
            text: root.title
            color: root.active ? Theme.fg : Theme.dim
            font.family: Theme.font
            font.pixelSize: 13
            font.bold: true
            elide: Text.ElideRight
        }

        Text {
            width: parent.width
            text: root.subtitle
            color: root.active ? Theme.accent : Theme.muted
            font.family: Theme.font
            font.pixelSize: 10
            elide: Text.ElideRight
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: root.available
        cursorShape: Qt.PointingHandCursor
        onClicked: root.activated()
    }
}
