import "."
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

PanelWindow {
    id: win
    WlrLayershell.namespace: "desktop-resource-menu"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    anchors { left: true; right: true; top: true; bottom: true }
    exclusiveZone: -1
    margins.top: 51
    visible: false
    color: "transparent"
    property string page: "memory"
    property var stats: null
    readonly property bool ram: page==="memory"
    readonly property bool net: page==="network"
    readonly property var rows: !stats ? [] : net ? stats.netRows : ram ? stats.memoryRows : stats.cpuRows
    function open() {
        stats=null
        visible=true
        Qt.callLater(()=>card.forceActiveFocus())
        slide.restart()
    }
    function close() { visible=false }
    function bytes(n) {
        const i=Math.max(0,Math.min(4,Math.floor(Math.log(Math.max(1,n))/Math.log(1024))))
        return (n/Math.pow(1024,i)).toFixed(i>0 ? 1 : 0)+" "+["Б","КиБ","МиБ","ГиБ","ТиБ"][i]
    }
    Process {
        id: sampler
        running: win.visible
        command: ["/usr/bin/python3",Quickshell.shellDir+"/scripts/resources.py"]
        stdout: SplitParser { onRead: line=>{ if(win.visible) win.stats=JSON.parse(line) } }
    }
    MouseArea { anchors.fill: parent; onClicked: win.close() }
    Rectangle {
        id: card
        width: Math.min(420,win.width-24)
        height: Math.min(body.implicitHeight+36,win.height-24)
        anchors.right: parent.right; anchors.rightMargin: 10
        y: 9
        color: Theme.cardSolid; border.color: Theme.accent; border.width: 1
        focus: true
        Keys.onEscapePressed: win.close()
        NumberAnimation { id: slide; target: card; property: "y"; from: -7; to: 9; duration: 160; easing.type: Easing.OutCubic }
        MouseArea { anchors.fill: parent }
        Flickable {
            anchors.fill: parent; anchors.margins: 18
            clip: true; contentHeight: body.implicitHeight; boundsBehavior: Flickable.StopAtBounds
            Column {
                id: body
                width: parent.width; spacing: 15
                Item {
                    width: parent.width; height: 30
                    ResourceLabel { text: "Система"; font.bold: true; font.pixelSize: 21 }
                    ResourceLabel { anchors.right: parent.right; width: 30; height: 30; horizontalAlignment: Text.AlignHCenter; text: "×"; font.pixelSize: 22; color: cross.containsMouse ? Theme.red : Theme.dim
                        MouseArea { id: cross; anchors.fill: parent; hoverEnabled: true; onClicked: win.close() }
                    }
                }
                Row {
                    width: parent.width; spacing: 4
                    Repeater {
                        model: ["memory","cpu","network"]
                        Rectangle {
                            required property string modelData
                            required property int index
                            width: (body.width-8)/3; height: 34
                            readonly property bool active: win.page===modelData
                            color: active ? Theme.accent : tab.containsMouse ? Theme.hover : Theme.raised
                            ResourceLabel { anchors.centerIn: parent; text: ["Память","Процессор","Сеть"][index]; font.bold: true; color: parent.active ? Theme.bg : Theme.fg }
                            MouseArea { id: tab; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.page=parent.modelData }
                        }
                    }
                }
                ResourceLabel { visible: !win.stats; text: sampler.running ? "Сбор показателей…" : "Не удалось получить показатели"; color: Theme.dim }
                Loader {
                    width: parent.width; active: !!win.stats
                    sourceComponent: Column {
                        readonly property var s: win.stats || ({})
                        width: body.width; spacing: 15
                        ResourceLabel { width: parent.width; font.pixelSize: 24; font.bold: true; color: Theme.accent
                            text: win.net ? "↓ "+win.bytes(s.down)+"/с" : win.ram ? win.bytes(s.ram)+"  /  "+win.bytes(s.total) : s.cpu+" %"
                        }
                        ResourceMeter { visible: !win.net; title: win.ram ? "Занято" : "Загрузка ЦП"; fraction: win.ram ? s.ram/s.total : s.cpu/100; detail: Math.round(fraction*100)+" %" }
                        ResourceMeter { visible: win.ram && s.swapTotal>0; title: "Подкачка"; fraction: s.swapTotal ? s.swap/s.swapTotal : 0; detail: win.bytes(s.swap)+" / "+win.bytes(s.swapTotal); tint: Theme.sky }
                        ResourceLabel { color: Theme.dim; text: win.net ? "↑  "+win.bytes(s.up)+"/с" : win.ram ? "Доступно   "+win.bytes(s.available) : "Логических ядер  "+s.cores+"     Процессов  "+s.count }
                        ResourceMeter { visible: !win.net; title: "Диск  /"; detail: win.bytes(s.disk)+" / "+win.bytes(s.diskTotal); fraction: s.disk/s.diskTotal; tint: Theme.sky }
                        Rectangle { width: parent.width; height: 1; color: Theme.border }
                        ResourceLabel { text: win.net ? "Интерфейс     ·     Получено / отправлено" : win.ram ? "Процессы по памяти  ·  RSS" : "Процессы по загрузке ЦП"; font.bold: true }
                        ResourceLabel { visible: win.net && !win.rows.length; text: "Нет активного сетевого подключения"; color: Theme.dim }
                        Column {
                            width: parent.width
                            Repeater {
                                model: win.rows
                                Item {
                                    required property var modelData
                                    width: body.width; height: 29
                                    ResourceLabel { height: parent.height; width: parent.width-value.width-12; text: parent.modelData[0] }
                                    ResourceLabel { id: value; anchors.right: parent.right; height: parent.height; color: Theme.sky
                                        text: win.net ? win.bytes(parent.modelData[1])+" / "+win.bytes(parent.modelData[2]) : win.ram ? win.bytes(parent.modelData[1]) : parent.modelData[2]+" %"
                                    }
                                }
                            }
                        }
                    }
                }
                Rectangle {
                    width: parent.width; height: 38; color: more.containsMouse ? Theme.hover : Theme.raised
                    ResourceLabel { anchors.centerIn: parent; text: win.net ? "Настройки сети  ↗" : "Диспетчер задач  ↗"; color: Theme.accent; font.bold: true }
                    MouseArea { id: more; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            win.close()
                            if (win.net) win.openNetwork()
                            else Quickshell.execDetached(["kitty","--title","Диспетчер задач","btop"])
                        }
                    }
                }
            }
        }
    }
    signal openNetwork()
}
