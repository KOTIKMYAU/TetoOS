import "."
import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io

Column {
    id: root
    required property string page
    required property var api
    signal settings(int section)
    property var info: ({})
    property string error: ""
    property bool input: page==="mic"
    readonly property string kind: input ? "source" : "sink"
    readonly property var devices: info[kind] || []
    readonly property var current: devices.find(d=>d.active) || null
    readonly property var wired: (info.devices||[]).find(d=>d.kind==="ethernet")
    readonly property var wifi: (info.devices||[]).find(d=>d.kind==="wifi")
    spacing: 10
    function request(op="",val="") {
        if (worker.running) return
        error=""
        worker.command=["/usr/bin/python3",Quickshell.shellDir+"/scripts/quick-devices.py",page].concat(op ? [op,String(val)] : [])
        worker.running=true
    }
    Component.onCompleted: request()
    onPageChanged: { input=page==="mic"; if (worker && !worker.running) Qt.callLater(()=>root.request()) }
    Process {
        id: worker
        stdout: SplitParser {
            onRead: line=>{
                const data=JSON.parse(line)
                if (data.error) root.error=data.error
                else { root.info=data; if (root.page!=="network") root.api.refreshVolume() }
            }
        }
        onExited: if (command[2]!==root.page) Qt.callLater(()=>root.request())
    }
    Timer { interval: 5000; running: !worker.running && !level.pressed && !root.error; repeat: true; onTriggered: root.request() }
    DeviceCaption { width: parent.width; visible: !!root.error; color: Theme.red; text: root.error; wrapMode: Text.Wrap }
    Column {
        visible: root.page==="network"; width: parent.width; spacing: 9
        DeviceChoice {
            icon: "󰈀"; title: "Ethernet"; picked: !!root.wired?.up
            sub: root.wired?.up ? [root.wired.name,root.wired.ip].filter(Boolean).join("  ·  ") : "Нет подключения"
            onClicked: root.settings(0)
        }
        DeviceChoice {
            icon: ""; title: "Wi-Fi"; picked: !!root.wifi && !!root.info.wifi; switchable: !!root.wifi
            sub: !root.wifi ? "Нет адаптера" : root.wifi.up ? root.wifi.name : picked ? "Выбрать сеть" : "Выключен"
            onClicked: root.settings(0)
            onToggle: root.request("wifi",picked?"off":"on")
        }
        DeviceChoice {
            icon: ""; title: "Bluetooth"; switchable: !!root.info.bluetooth; picked: !!root.info.on
            sub: !switchable ? "Нет адаптера" : picked ? (root.info.paired||[]).join(", ") || "Поиск устройств" : "Выключен"
            onToggle: root.request("bt",picked?"off":"on")
            onClicked: root.settings(1)
        }
        DeviceChoice { icon: "⇅"; title: "Скорость и трафик"; onClicked: root.api.panelToggle("traffic") }
        DeviceChoice { icon: ""; title: "Настройки сети"; onClicked: root.settings(0) }
    }
    Column {
        visible: root.page!=="network"; width: parent.width; spacing: 12
        Row {
            width: parent.width; spacing: 8
            Repeater {
                model: ["Вывод","Микрофон"]
                DeviceChoice {
                    required property int index
                    required property string modelData
                    title: modelData; icon: index ? "" : ""; width: (root.width-8)/2
                    picked: root.input===(index===1); action: picked ? "✓" : ""
                    onClicked: root.input=index===1
                }
            }
        }
        DeviceChoice {
            visible: !!root.current
            title: root.current?.label || ""; sub: root.current?.muted ? "Звук выключен" : Math.round(level.value)+" %"
            icon: root.current?.muted ? "" : root.input ? "" : ""
            picked: !root.current?.muted; switchable: true
            onToggle: root.request(root.kind+"-mute","toggle")
            onClicked: toggle()
        }
        Slider {
            id: level; width: parent.width; height: 26; visible: !!root.current
            from: 0; to: 100; stepSize: 1; value: root.current?.level || 0
            enabled: !worker.running
            onPressedChanged: if (!pressed && root.current) root.request(root.kind+"-volume",Math.round(value))
            background: Rectangle {
                x: level.leftPadding; y: level.height/2-3; width: level.availableWidth; height: 6; color: Theme.hover
                Rectangle { width: level.visualPosition*parent.width; height: parent.height; color: Theme.accent }
            }
            handle: Rectangle { x: level.leftPadding+level.visualPosition*(level.availableWidth-width); y: level.height/2-8; width: 16; height: 16; color: Theme.accent }
        }
        DeviceCaption { text: root.devices.length ? "Устройства" : worker.running ? "Загрузка…" : "Нет доступных устройств" }
        ListView {
            width: parent.width; height: Math.min(contentHeight,202); clip: true; spacing: 6; model: root.devices
            delegate: DeviceChoice {
                required property var modelData
                width: ListView.view.width; title: modelData.label; picked: modelData.active; action: picked ? "✓" : "›"
                onClicked: root.request(root.kind,modelData.name)
            }
        }
        DeviceChoice { title: "Микшер приложений"; icon: ""; onClicked: { root.api.closePanels(); Quickshell.execDetached(["pavucontrol"]) } }
    }
}
