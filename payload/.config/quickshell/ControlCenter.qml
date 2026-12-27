import "."
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import Quickshell.Hyprland
import QtQuick.Controls

PanelWindow {
    id: win

    WlrLayershell.namespace: "desktop-controls"

    property var api
    property var notif
    required property var widgetPreferences
    property var wifiOn: true
    property var btPresent: false
    property var btOn: false

    visible: false
    anchors { top: true; right: true }
    margins { top: 60; right: 10 }
    implicitWidth: 452
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    HyprlandFocusGrab { windows: [win]; active: win.visible; onCleared: win.close() }
    property string page: "control-center"
    readonly property bool home: page==="control-center"
    readonly property var titles: ({"control-center":"Центр управления", audio:"Звук", mic:"Микрофон", network:"Подключения", notifications:"Уведомления", widgets:"Виджеты", player:"Плеер"})
    implicitHeight: card.implicitHeight
    exclusiveZone: -1
    color: "transparent"

    function open(section) {
        page=section || "control-center"
        visible=true
        reveal.restart()
        if (home) refresh()
        if (page==="audio" || home) api.refreshVolume()
        Qt.callLater(()=>card.forceActiveFocus())
    }
    NumberAnimation { id: reveal; target: card; property: "opacity"; from: 0.4; to: 1; duration: 130 }
    function close() { visible = false }
    function toggle() { visible ? close() : open() }
    function refresh() { wifiProc.running = true; btProc.running = true }

    Process {
        id: wifiProc
        command: ["sh", "-c", "nmcli -t -f WIFI g 2>/dev/null"]
        stdout: SplitParser {
            onRead: line => { win.wifiOn = line.trim() === "enabled" }
        }
        onExited: wifiProc.running = false
    }

    Process {
        id: btProc
        command: ["sh", "-c", "bluetoothctl show 2>/dev/null | grep -E 'Powered|Controller'"]
        stdout: SplitParser {
            onRead: line => {
                if (line.includes("Powered: yes")) win.btOn = true
                if (line.includes("Powered: no")) win.btOn = false
                if (line.includes("Controller")) win.btPresent = true
            }
        }
        onExited: btProc.running = false
    }

    Process { id: wifiSet; onExited: wifiProc.running = true }
    Process { id: btSet; onExited: btProc.running = true }

    Timer {
        interval: 6000
        running: win.visible && win.home
        repeat: true
        onTriggered: win.refresh()
    }




    Rectangle {
        id: card
        anchors { left: parent.left; right: parent.right; top: parent.top }
        implicitHeight: column.implicitHeight + 36
        height: implicitHeight
        color: Theme.cardSolid
        border.color: Theme.accent
        focus: true
        Keys.onEscapePressed: win.close()
        Column {
            id: column
            anchors { left: parent.left; right: parent.right; top: parent.top }
            anchors.margins: 18
            spacing: 14
            Item {
                width: parent.width; height: 34
                ControlTile { id: back; visible: !win.home; width: 34; height: 34; label: ""; symbol: ""; onClicked: win.open("control-center") }
                Text {
                    anchors.verticalCenter: parent.verticalCenter; x: win.home ? 0 : 46
                    text: win.titles[win.page]; color: Theme.fg; font.pixelSize: 20; font.bold: true
                }
                ControlTile { anchors.right: parent.right; width: 34; height: 34; label: ""; symbol: ""; onClicked: win.close() }
            }
            Grid {
                visible: win.home
                width: parent.width; columns: 2; spacing: 8
                Repeater {
                    model: [["audio","","Звук"],["player","","Плеер"],["notifications","","Уведомления"],["widgets","","Виджеты"],["network","","Сеть"],["settings","","Параметры"]]
                    ControlTile {
                        required property var modelData
                        width: (column.width-8)/2; height: 50
                        symbol: modelData[1]; label: modelData[2]
                        onClicked: win.api.panelToggle(modelData[0])
                    }
                }
            }
            Loader {
                active: win.page==="player" && win.visible
                visible: active; width: parent.width
                sourceComponent: DesktopMediaCard { }
            }
            Row {
                width: parent.width
                spacing: 8

                visible: win.home
                /* Wi-Fi */
                Rectangle {
                    width: (parent.width - 16) / 3
                    height: 62
                    radius: Theme.corner
                    color: win.wifiOn ? Theme.selected : Theme.raised
                    border.width: 1
                    border.color: win.wifiOn ? Theme.borderStrong : Theme.hover

                    Column {
                        anchors.centerIn: parent
                        spacing: 4
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: ""
                            color: win.wifiOn ? Theme.accent : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 17
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: win.wifiOn ? "Wi-Fi" : "Wi-Fi выкл"
                            color: win.wifiOn ? Theme.fg : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 10
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            wifiSet.command = ["sh", "-c", "nmcli radio wifi " + (win.wifiOn ? "off" : "on")]
                            wifiSet.running = true
                        }
                    }
                }

                /* Bluetooth */
                Rectangle {
                    width: (parent.width - 16) / 3
                    height: 62
                    radius: Theme.corner
                    opacity: win.btPresent ? 1.0 : 0.45
                    color: win.btOn ? Theme.selected : Theme.raised
                    border.width: 1
                    border.color: win.btOn ? Theme.borderStrong : Theme.hover

                    Column {
                        anchors.centerIn: parent
                        spacing: 4
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: ""
                            color: win.btOn ? Theme.accent : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 17
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: !win.btPresent ? "Нет адаптера" : (win.btOn ? "Bluetooth" : "Bluetooth выкл")
                            color: win.btOn ? Theme.fg : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 10
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        enabled: win.btPresent
                        onClicked: {
                            btSet.command = ["sh", "-c", "bluetoothctl power " + (win.btOn ? "off" : "on")]
                            btSet.running = true
                        }
                    }
                }

                /* DND */
                Rectangle {
                    width: (parent.width - 16) / 3
                    height: 62
                    radius: Theme.corner
                    color: win.api && win.api.dnd ? Theme.selected : Theme.raised
                    border.width: 1
                    border.color: win.api && win.api.dnd ? Theme.borderStrong : Theme.hover

                    Column {
                        anchors.centerIn: parent
                        spacing: 4
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: ""
                            color: win.api && win.api.dnd ? Theme.peach : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 17
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: win.api && win.api.dnd ? "Не беспокоить" : "Не беспокоить"
                            color: win.api && win.api.dnd ? Theme.fg : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 10
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: if (win.api) win.api.dndToggle()
                    }
                }
            }

            Loader {
                active: win.visible && ["audio","mic","network"].includes(win.page)
                visible: active
                width: parent.width
                sourceComponent: QuickDevices {
                    page: win.page
                    api: win.api
                    onSettings: section => win.deviceSettings(section)
                }
            }
            Column {
                visible: win.page==="widgets"; width: parent.width; spacing: 12
            Text {
                text: "Виджеты рабочего стола"
                color: Theme.fg
                font.family: Theme.font
                font.pixelSize: 12
                font.bold: true
            }

            Grid {
                id: widgetGrid
                width: parent.width
                columns: 2
                spacing: 8

                Repeater {
                    model: [
                        { key: "weather", title: "Погода", icon: "\uf0c2" },
                        { key: "media", title: "Плеер", icon: "\uf001" },
                        { key: "clock", title: "Часы и дата", icon: "\uf017" },
                        { key: "quickActions", title: "Быстрые действия", icon: "\uf1de" }
                    ]

                    DesktopToggleTile {
                        required property var modelData

                        width: (widgetGrid.width - widgetGrid.spacing) / 2
                        height: 50
                        icon: modelData.icon
                        title: modelData.title
                        active: win.widgetPreferences[modelData.key]
                        subtitle: active ? "На рабочем столе" : "Скрыт"
                        onActivated: {
                            const prefs = win.widgetPreferences
                            prefs[modelData.key] = !prefs[modelData.key]
                            prefs.sync()
                        }
                    }
                }
            }

            Text {
                text: "Перетащи виджет за заголовок на свободное место или на другой виджет"
                width: parent.width
                wrapMode: Text.WordWrap
                color: Theme.muted
                font.family: Theme.font
                font.pixelSize: 10
            }

            ControlTile {
                width: parent.width
                label: "Вернуть исходное расположение"
                symbol: "↺"
                onClicked: {
                    win.widgetPreferences.widgetLayout="{}"
                    win.widgetPreferences.sync()
                }
            }
            }
            Column {
                visible: win.page==="notifications"; width: parent.width; spacing: 12
                ControlTile { width: parent.width; label: win.api.dnd ? "Не беспокоить  ·  Вкл" : "Не беспокоить  ·  Выкл"; symbol: ""; onClicked: win.api.dndToggle() }

            Row {
                width: parent.width

                Text {
                    text: "Уведомления"
                    color: Theme.fg
                    font.family: Theme.font
                    font.pixelSize: 12
                    font.bold: true
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item { width: parent.width - 196; height: 1 }

                Rectangle {
                    width: 92; height: 24; radius: Theme.corner
                    color: clearMouse.containsMouse ? Theme.hover : Theme.raised
                    Text {
                        anchors.centerIn: parent
                        text: "Очистить"
                        color: Theme.dim
                        font.family: Theme.font
                        font.pixelSize: 10
                    }
                    MouseArea {
                        id: clearMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: if (win.notif) win.notif.clearAll()
                    }
                }
            }

            Text {
                width: parent.width
                visible: !win.notif || win.notif.items.length === 0
                text: "Нет уведомлений"
                color: Theme.muted
                font.family: Theme.font
                font.pixelSize: 12
                horizontalAlignment: Text.AlignHCenter
                topPadding: 6
                bottomPadding: 6
            }

            ListView {
                id: notifList
                width: parent.width
                height: Math.min(contentHeight, 320)
                visible: win.notif && win.notif.items.length > 0
                clip: true
                spacing: 6
                model: win.notif ? win.notif.items : []
                boundsBehavior: Flickable.StopAtBounds

                delegate: Rectangle {
                    required property var modelData

                    width: notifList.width
                    height: nContent.implicitHeight + 16
                    radius: Theme.corner
                    color: Theme.raised

                    Image {
                        id: nIcon
                        sourceSize: Qt.size(44, 44)
                        anchors { left: parent.left; top: parent.top }
                        anchors.margins: 8
                        width: 22; height: 22
                        source: modelData.appIcon ? Quickshell.iconPath(modelData.appIcon, "dialog-information") : ""
                        visible: source != ""
                        fillMode: Image.PreserveAspectFit
                    }

                    Column {
                        id: nContent
                        anchors { left: parent.left; leftMargin: nIcon.visible ? 38 : 10; right: parent.right; rightMargin: 30; top: parent.top }
                        anchors.topMargin: 8
                        spacing: 1

                        Text {
                            width: parent.width
                            text: modelData.summary !== "" ? modelData.summary : modelData.appName
                            color: Theme.fg
                            font.family: Theme.font
                            font.pixelSize: 12
                            font.bold: true
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }

                        Text {
                            width: parent.width
                            visible: text !== ""
                            text: modelData.body
                            color: Theme.dim
                            font.family: Theme.font
                            font.pixelSize: 11
                            wrapMode: Text.Wrap
                            maximumLineCount: 3
                            elide: Text.ElideRight
                        }
                    }

                    Text {
                        anchors { top: parent.top; right: parent.right }
                        anchors.margins: 8
                        text: "✕"
                        color: Theme.muted
                        font.family: Theme.font
                        font.pixelSize: 11

                        MouseArea {
                            anchors.fill: parent
                            anchors.margins: -5
                            onClicked: win.notif.dismiss(modelData)
                        }
                    }
                }
            }
        }
    }
    }
    signal deviceSettings(int section)
}
