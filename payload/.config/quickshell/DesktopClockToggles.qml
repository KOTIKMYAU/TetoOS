import QtQuick
import Quickshell
import Quickshell.Io

Item {
    id: root

    implicitWidth: 440
    implicitHeight: column.implicitHeight

    property var api
    property bool showClock: true
    property bool showQuickActions: true

    property var now: new Date()
    property string netState: "wifi-off"
    property bool btPresent: false
    property bool btOn: false
    property bool nightOn: false

    readonly property bool focusOn: api ? !!api.dnd : false
    readonly property string timeText: pad2(now.getHours()) + ":" + pad2(now.getMinutes())
    readonly property string dateText: dayNames[now.getDay()] + ", " + pad2(now.getDate()) + "/" + pad2(now.getMonth() + 1)
    readonly property var dayNames: ["вс", "пн", "вт", "ср", "чт", "пт", "сб"]

    function pad2(value) {
        return value < 10 ? "0" + value : "" + value
    }

    function refreshNet() {
        if (!netProcess.running)
            netProcess.running = true
    }

    function refreshBluetooth() {
        btPresent = false
        btOn = false
        if (!btProcess.running)
            btProcess.running = true
    }

    function toggleNet() {
        if (netState === "ethernet") {
            if (api)
                api.panelToggle("control-center")
            return
        }
        const turningOff = netState === "wifi-on"
        netState = turningOff ? "wifi-off" : "wifi-on"
        if (api)
            api.networkToggle()
        netRetry.restart()
    }

    function toggleBluetooth() {
        if (!btPresent)
            return
        btOn = !btOn
        if (api)
            api.bluetoothToggle()
        btRetry.restart()
    }

    function toggleFocus() {
        if (api)
            api.dndToggle()
    }

    function toggleNight() {
        nightOn = !nightOn
        nightProcess.command = ["sh", "-c", nightOn
            ? "timeout 1 pgrep -x hyprsunset >/dev/null 2>&1 || (setsid hyprsunset >/dev/null 2>&1 &); sleep 0.6; hyprctl hyprsunset temperature 4000 >/dev/null 2>&1 || true"
            : "hyprctl hyprsunset identity >/dev/null 2>&1 || true"]
        nightProcess.running = true
    }

    Process {
        id: netProcess
        command: ["sh", "-c",
            "if nmcli -t -f TYPE,STATE connection show --active 2>/dev/null | grep -q '^802-3-ethernet:activated'; then echo ethernet; " +
            "elif nmcli -t -f WIFI g 2>/dev/null | grep -q '^enabled'; then echo wifi-on; " +
            "else echo wifi-off; fi"]
        stdout: SplitParser {
            onRead: line => {
                const value = line.trim()
                if (value === "ethernet" || value === "wifi-on" || value === "wifi-off")
                    root.netState = value
            }
        }
        onExited: running = false
    }

    Process {
        id: btProcess
        command: ["sh", "-c", "timeout 2 bluetoothctl show 2>/dev/null | grep -E 'Powered|Controller' || true"]
        stdout: SplitParser {
            onRead: line => {
                if (line.indexOf("Controller") >= 0)
                    root.btPresent = true
                if (line.indexOf("Powered: yes") >= 0)
                    root.btOn = true
                else if (line.indexOf("Powered: no") >= 0)
                    root.btOn = false
            }
        }
        onExited: running = false
    }

    Process {
        id: nightProcess
        onExited: running = false
    }

    Timer {
        interval: 1000
        running: root.showClock
        triggeredOnStart: true
        repeat: true
        onTriggered: root.now = new Date()
    }

    Timer {
        interval: 15000
        running: root.showQuickActions
        triggeredOnStart: true
        repeat: true
        onTriggered: {
            root.refreshNet()
            root.refreshBluetooth()
        }
    }

    Timer {
        id: netRetry
        interval: 1600
        repeat: false
        onTriggered: root.refreshNet()
    }

    Timer {
        id: btRetry
        interval: 1600
        repeat: false
        onTriggered: root.refreshBluetooth()
    }

    Column {
        id: column

        width: parent.width
        spacing: 14

        Column {
            visible: root.showClock
            width: parent.width
            spacing: 2
            topPadding: 8
            bottomPadding: 10

            Text {
                width: parent.width
                text: root.timeText
                horizontalAlignment: Text.AlignHCenter
                color: Theme.accent
                font.family: Theme.font
                font.pixelSize: 82
                font.weight: Font.Bold
                font.letterSpacing: 4
            }

            Text {
                width: parent.width
                text: root.dateText
                horizontalAlignment: Text.AlignHCenter
                color: Theme.dim
                font.family: Theme.font
                font.pixelSize: 14
            }
        }

        Grid {
            id: grid

            visible: root.showQuickActions
            width: parent.width
            columns: 2
            columnSpacing: 10
            rowSpacing: 10

            DesktopToggleTile {
                width: (grid.width - 10) / 2
                icon: root.netState === "ethernet" ? "\uf6ff" : "\uf1eb"
                title: root.netState === "ethernet" ? "Ethernet" : "Wi-Fi"
                subtitle: root.netState === "ethernet"
                          ? "Проводное"
                          : (root.netState === "wifi-on" ? "Вкл." : "Выкл.")
                active: root.netState !== "wifi-off"
                onActivated: root.toggleNet()
            }

            DesktopToggleTile {
                width: (grid.width - 10) / 2
                icon: "\uf293"
                title: "Bluetooth"
                subtitle: !root.btPresent ? "Нет адаптера" : (root.btOn ? "Вкл." : "Выкл.")
                active: root.btOn
                available: root.btPresent
                onActivated: root.toggleBluetooth()
            }

            DesktopToggleTile {
                width: (grid.width - 10) / 2
                icon: "\uf1f6"
                title: "Фокус"
                subtitle: root.focusOn ? "Вкл." : "Выкл."
                active: root.focusOn
                onActivated: root.toggleFocus()
            }

            DesktopToggleTile {
                width: (grid.width - 10) / 2
                icon: "\uf186"
                title: "Ночник"
                subtitle: root.nightOn ? "Вкл." : "Выкл."
                active: root.nightOn
                onActivated: root.toggleNight()
            }
        }
    }
}
