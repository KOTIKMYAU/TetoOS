import QtQuick

Rectangle {
    id: frame

    required property var widget
    signal grabbed(point position)
    signal moved(point position)
    signal dropped(point position)
    signal aborted()

    implicitWidth: body.implicitWidth + 14
    implicitHeight: body.implicitHeight + titleBar.height + 13
    color: Theme.cardSolid
    radius: Theme.corner
    border.color: Theme.borderStrong

    Rectangle {
        id: titleBar
        anchors { top: parent.top; left: parent.left; right: parent.right; margins: 3 }
        height: 28
        color: Theme.titleBar
        radius: 2
        border.color: Theme.bevel

        Text {
            anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
            text: frame.widget.icon + "  " + frame.widget.title
            color: Theme.fg
            font.family: Theme.font
            font.pixelSize: 12
            font.bold: true
        }

        MouseArea {
            anchors.fill: parent
            preventStealing: true
            cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
            onPressed: mouse => frame.grabbed(mapToItem(null, mouse.x, mouse.y))
            onPositionChanged: mouse => {
                if (pressed) frame.moved(mapToItem(null, mouse.x, mouse.y))
            }
            onReleased: mouse => frame.dropped(mapToItem(null, mouse.x, mouse.y))
            onCanceled: frame.aborted()
        }
    }

    Loader {
        id: body
        anchors { top: titleBar.bottom; left: parent.left; right: parent.right; margins: 7 }
        sourceComponent: frame.widget.body
    }
}
