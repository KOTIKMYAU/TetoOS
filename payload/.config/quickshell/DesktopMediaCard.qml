import QtQuick
import Quickshell
import Quickshell.Services.Mpris
import Quickshell.Widgets

Item {
    id: root

    implicitWidth: 540
    implicitHeight: 196

    readonly property var player: Mpris.players.values.length > 0 ? Mpris.players.values[0] : null
    readonly property real trackLength: (player && player.length > 0) ? player.length : 0
    property real shownPosition: 0
    readonly property real progress: trackLength > 0
                                          ? Math.max(0, Math.min(1, shownPosition / trackLength))
                                          : 0

    function fmtTime(seconds) {
        if (seconds === null || seconds === undefined || isNaN(seconds) || seconds < 0)
            return "0:00"
        const total = Math.floor(seconds)
        const minutes = Math.floor(total / 60)
        const rest = total % 60
        return minutes + ":" + (rest < 10 ? "0" : "") + rest
    }

    function seekAt(ratio) {
        if (!player || !player.canSeek || trackLength <= 0)
            return
        const value = Math.max(0, Math.min(1, ratio)) * trackLength
        player.position = value
        shownPosition = value
    }

    onPlayerChanged: shownPosition = player ? player.position : 0

    Timer {
        interval: 500
        running: root.player !== null && root.player.isPlaying
        repeat: true
        onTriggered: {
            if (root.player) {
                // Quickshell only refreshes `position` when this signal is
                // emitted; reading it alone would keep returning a stale value.
                root.player.positionChanged()
                root.shownPosition = root.player.position
            }
        }
    }

    Rectangle {
        x: 0
        y: 4
        width: card.width
        height: card.height
        radius: Theme.corner
        color: "#40000000"
    }

    Rectangle {
        id: card

        width: root.width
        height: root.height
        radius: Theme.corner
        border.width: 1
        border.color: Theme.borderStrong
        color: Theme.cardSolid

        Row {
            anchors.fill: parent
            anchors.margins: 16
            spacing: 15

            ClippingRectangle {
                width: 118
                height: 118
                radius: Theme.corner
                color: Theme.field
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    anchors.centerIn: parent
                    text: "\uf001"
                    color: Theme.accent
                    font.family: Theme.font
                    font.pixelSize: 34
                }

                Image {
                    id: art
                    sourceSize.width: 256

                    anchors.fill: parent
                    source: root.player ? root.player.trackArtUrl : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: false
                }
            }

            Column {
                width: parent.width - 118 - 15
                anchors.verticalCenter: parent.verticalCenter
                spacing: 3

                Text {
                    width: parent.width
                    text: root.player && root.player.trackTitle !== ""
                          ? root.player.trackTitle
                          : "Ничего не играет"
                    color: root.player ? Theme.fg : Theme.muted
                    font.family: Theme.font
                    font.pixelSize: 16
                    font.bold: true
                    elide: Text.ElideRight
                }

                Text {
                    width: parent.width
                    text: root.player
                          ? (root.player.trackArtist || root.player.trackAlbum || "Неизвестный исполнитель")
                          : "Включите музыку или видео"
                    color: Theme.muted
                    font.family: Theme.font
                    font.pixelSize: 11
                    elide: Text.ElideRight
                }

                Item { width: 1; height: 8 }

                Rectangle {
                    width: parent.width
                    height: 4
                    radius: 2
                    color: Theme.field

                    Rectangle {
                        width: parent.width * root.progress
                        height: parent.height
                        radius: 2
                        color: root.player ? Theme.accent : Theme.bevel
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: mouse => root.seekAt(mouse.x / width)
                    }
                }

                Row {
                    width: parent.width

                    Text {
                        text: root.fmtTime(root.shownPosition)
                        color: Theme.dim
                        font.family: Theme.font
                        font.pixelSize: 9
                    }

                    Item { width: parent.width - 70; height: 1 }

                    Text {
                        text: root.fmtTime(root.trackLength)
                        color: Theme.dim
                        font.family: Theme.font
                        font.pixelSize: 9
                    }
                }

                Row {
                    width: parent.width
                    spacing: 18
                    height: 22

                    Item {
                        width: 20
                        height: parent.height
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            anchors.centerIn: parent
                            text: "\uf04a"
                            color: root.player && root.player.canGoPrevious
                                   ? (prevMouse.containsMouse ? Theme.fg : Theme.dim)
                                   : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 13
                        }

                        MouseArea {
                            id: prevMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: root.player && root.player.canGoPrevious
                            onClicked: root.player.previous()
                        }
                    }

                    Item {
                        width: 22
                        height: parent.height
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            anchors.centerIn: parent
                            text: root.player && root.player.isPlaying ? "\uf04c" : "\uf04b"
                            color: root.player && root.player.canTogglePlaying
                                   ? (playMouse.containsMouse ? Theme.fg : Theme.accent)
                                   : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 15
                        }

                        MouseArea {
                            id: playMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: root.player && root.player.canTogglePlaying
                            onClicked: root.player.togglePlaying()
                        }
                    }

                    Item {
                        width: 20
                        height: parent.height
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            anchors.centerIn: parent
                            text: "\uf04e"
                            color: root.player && root.player.canGoNext
                                   ? (nextMouse.containsMouse ? Theme.fg : Theme.dim)
                                   : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 13
                        }

                        MouseArea {
                            id: nextMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: root.player && root.player.canGoNext
                            onClicked: root.player.next()
                        }
                    }
                }
            }
        }
    }
}
