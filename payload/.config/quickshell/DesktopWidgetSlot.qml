import "."
import QtQuick

Item {
    id: slot
    required property var board
    required property var info
    required property bool shown
    required property real initialX
    required property real initialY
    readonly property var saved: board.positions[info.key]
    readonly property bool moving: board.moving === slot
    readonly property bool active: shown
    readonly property int naturalWidth: info.key === "weather" || info.key === "media" ? 554 : 454
    readonly property real naturalHeight: loader.item ? loader.item.implicitHeight : 0
    readonly property bool rightSide: saved ? !!saved.right || saved.x+naturalWidth/2 > board.width/2 : initialX>18
    readonly property real preferredY: saved ? saved.y : initialY
    readonly property var fit: board.fitted[info.key] || ({x:0,y:0,w:0,h:0,k:1})
    visible: active
    width: fit.w
    height: fit.h
    x: moving ? board.dragX : fit.x
    y: moving ? board.dragY : fit.y
    z: moving ? 2 : 0
    Loader {
        id: loader
        active: slot.shown
        width: slot.naturalWidth
        scale: slot.fit.k
        transformOrigin: Item.TopLeft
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
}
