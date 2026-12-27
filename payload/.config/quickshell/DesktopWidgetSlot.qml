import "."
import QtQuick

Loader {
    id: slot
    required property var board
    required property var info
    required property bool shown
    required property real initialX
    required property real initialY
    readonly property var saved: board.positions[info.key]
    readonly property bool moving: board.moving === slot
    active: shown
    visible: active
    width: active ? Math.min(parent.width, info.key === "weather" || info.key === "media" ? 554 : 454) : 0
    height: active && item ? item.implicitHeight : 0
    x: board.limitX(slot, moving ? board.dragX : saved ? saved.x : initialX)
    y: board.limitY(slot, moving ? board.dragY : saved ? saved.y : initialY)
    z: moving ? 2 : 0
    sourceComponent: DesktopWidgetFrame {
        widget: slot.info
        onGrabbed: point => slot.board.begin(slot,point)
        onMoved: point => slot.board.move(point)
        onDropped: point => slot.board.drop(point)
        onAborted: slot.board.moving = null
        border.color: slot.board.target === slot || slot.moving ? Theme.accent : Theme.borderStrong
        border.width: slot.board.target === slot || slot.moving ? 2 : 1
    }
}
