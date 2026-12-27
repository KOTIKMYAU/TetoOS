import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Services.Notifications

Item {
    id: root

    property bool dnd: false
    property var items: []
    property var popups: []
    readonly property int popupLimit: 4

    NotificationServer {
        id: server
        keepOnReload: true
        bodySupported: true
        bodyMarkupSupported: false
        actionsSupported: false
        actionIconsSupported: false
        imageSupported: false
        inlineReplySupported: false

        onNotification: n => root.handle(n)
    }

    function sync() {
        root.items = server.trackedNotifications.values.slice()
        const activePopups = root.popups.filter(n => root.items.includes(n))
        if (activePopups.length !== root.popups.length)
            root.popups = activePopups
    }

    Connections {
        target: server.trackedNotifications
        function onValuesChanged() { root.sync() }
        function onObjectInsertedPost() { root.sync() }
        function onObjectRemovedPost() { root.sync() }
    }

    Component.onCompleted: sync()

    function handle(n) {
        n.tracked = true
        root.sync()
        if (root.dnd)
            return
        root.popups = [n].concat(root.popups.filter(x => x !== n)).slice(0, root.popupLimit)
    }

    function removePopup(n) {
        root.popups = root.popups.filter(x => x !== n)
    }

    function dismiss(n) {
        n.dismiss()
        root.removePopup(n)
    }

    function clearAll() {
        const snapshot = root.items.slice()
        for (let i = 0; i < snapshot.length; i++)
            snapshot[i].dismiss()
        root.popups = []
    }

    function dismissLatest() {
        if (root.items.length > 0)
            root.items[0].dismiss()
        if (root.popups.length > 0)
            root.removePopup(root.popups[0])
    }

    /* Всплывающие уведомления справа снизу, чтобы не закрывать часы */
    PanelWindow {
        WlrLayershell.namespace: "quickshell-notif"
        visible: root.popups.length > 0
        anchors { bottom: true; right: true }
        margins { bottom: 16; right: 12 }
        implicitWidth: 380
        implicitHeight: stack.implicitHeight + 24
        exclusiveZone: -1
        color: "transparent"

        Column {
            id: stack
            anchors { top: parent.top; left: parent.left; right: parent.right }
            anchors.margins: 12
            spacing: 8

            Repeater {
                // Keep the delegates alive when the notification queue changes.
                model: root.popupLimit

                Rectangle {
                    id: card
                    required property int index
                    readonly property var notification: root.popups[index] ?? null

                    visible: notification !== null
                    width: stack.width
                    height: content.implicitHeight + 22
                    radius: Theme.corner
                    color: Theme.card
                    border.width: 1
                    border.color: notification?.urgency === 2 ? Qt.alpha(Theme.red, 0.53) : Theme.borderStrong

                    Timer {
                        id: popupTimer
                        interval: 6000
                        onTriggered: root.removePopup(card.notification)
                    }

                    onNotificationChanged: {
                        if (notification)
                            popupTimer.restart()
                        else
                            popupTimer.stop()
                    }

                    Image {
                        id: appIcon
                        anchors { left: parent.left; top: parent.top }
                        anchors.margins: 11
                        width: 26; height: 26
                        source: card.notification?.appIcon ? Quickshell.iconPath(card.notification.appIcon, "dialog-information") : ""
                        visible: source != ""
                        fillMode: Image.PreserveAspectFit
                    }

                    Column {
                        id: content
                        anchors { left: parent.left; right: parent.right; top: parent.top }
                        anchors.leftMargin: appIcon.visible ? 47 : 12
                        anchors.rightMargin: 30
                        anchors.topMargin: 10
                        spacing: 2

                        Text {
                            width: parent.width
                            text: card.notification?.appName || "Уведомление"
                            color: Theme.accent
                            font.family: Theme.font
                            font.pixelSize: 11
                            elide: Text.ElideRight
                        }

                        Text {
                            width: parent.width
                            text: card.notification?.summary ?? ""
                            color: Theme.fg
                            font.family: Theme.font
                            font.pixelSize: 13
                            font.bold: true
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }

                        Text {
                            width: parent.width
                            visible: text !== ""
                            text: card.notification?.body ?? ""
                            color: Theme.dim
                            font.family: Theme.font
                            font.pixelSize: 12
                            wrapMode: Text.Wrap
                            maximumLineCount: 4
                            elide: Text.ElideRight
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.dismiss(card.notification)
                    }

                    Text {
                        anchors { top: parent.top; right: parent.right }
                        anchors.margins: 8
                        text: "✕"
                        color: Theme.muted
                        font.family: Theme.font
                        font.pixelSize: 12

                        MouseArea {
                            anchors.fill: parent
                            anchors.margins: -6
                            onClicked: root.dismiss(card.notification)
                        }
                    }
                }
            }
        }
    }
}
