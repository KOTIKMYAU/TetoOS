import "."
import QtQuick

Column {
    required property string title
    required property string detail
    required property real fraction
    property color tint: Theme.accent
    width: parent.width; spacing: 8
    Item {
        width: parent.width; height: 20
        ResourceLabel { text: parent.parent.title; color: Theme.dim }
        ResourceLabel { anchors.right: parent.right; text: parent.parent.detail; font.bold: true }
    }
    Rectangle {
        width: parent.width; height: 6; color: Theme.hover
        Rectangle {
            height: parent.height
            width: parent.width*Math.min(1,Math.max(0,parent.parent.fraction))
            color: parent.parent.tint
            Behavior on width { NumberAnimation { duration: 230 } }
        }
    }
}
