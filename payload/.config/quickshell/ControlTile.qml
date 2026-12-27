import QtQuick

Rectangle {
    id: btn
    required property string label
    property string symbol: ""
    signal clicked()
    height: 40
    color: hit.containsMouse ? Theme.selected : Theme.raised
    border.color: hit.containsMouse ? Theme.accent : Theme.border
    Row {
        anchors.centerIn: parent; spacing: btn.label && btn.symbol ? 10 : 0
        Text { text: btn.symbol; font.family: Theme.font; font.pixelSize: 16; color: Theme.accent; anchors.verticalCenter: parent.verticalCenter }
        Text { text: btn.label; font.pixelSize: 14; color: Theme.fg; font.weight: Font.DemiBold; anchors.verticalCenter: parent.verticalCenter }
    }
    MouseArea { id: hit; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: btn.clicked() }
}
