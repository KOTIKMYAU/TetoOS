import "."
import QtQuick
import Quickshell

Item {
    id: card
    required property string kind
    required property var stats
    required property var api
    implicitWidth: 440
    implicitHeight: 108
    readonly property bool network: kind === "traffic"
    readonly property bool cpu: kind === "cpu"
    readonly property bool disk: kind === "storage"
    readonly property real used: (disk ? stats.disk : stats.ram) || 0
    readonly property real total: (disk ? stats.diskTotal : stats.total) || 0
    readonly property real percent: cpu ? stats.cpu || 0 : 100 * used / Math.max(1,total)
    readonly property color ink: !network && percent >= 90 ? Theme.red : Theme.accent

    function size(n) {
        const units = ["Б","КиБ","МиБ","ГиБ","ТиБ"]
        let i = 0
        while (n >= 1024 && i < units.length-1) { n /= 1024; i++ }
        return n.toFixed(i && n < 100 ? 1 : 0).replace(".",",") + " " + units[i]
    }

    Rectangle {
        anchors.fill: parent
        color: mouse.containsMouse ? Theme.hover : Theme.raised
        radius: Theme.corner
    }
    component Label: Text {
        font.family: Theme.font
        color: Theme.dim
        font.pixelSize: 14
    }
    Label {
        x: 16; y: 9
        font.pixelSize: 27
        font.bold: true
        color: card.ink
        text: !card.stats.total ? "…" : card.network ? "↓ " + card.size(card.stats.down) + "/с"
            : Math.round(card.percent) + " %"
    }
    Label {
        anchors.right: parent.right
        anchors.rightMargin: 16
        y: card.network ? 15 : 19
        font.pixelSize: card.network ? 19 : 15
        color: card.network ? Theme.green : Theme.fg
        text: !card.stats.total ? "" : card.network ? "↑ " + card.size(card.stats.up) + "/с"
            : card.cpu ? "Потоков ЦП  " + card.stats.cores
            : card.size(card.used) + " из " + card.size(card.total)
    }
    Rectangle {
        x: 16; y: 54; width: parent.width-32; height: 10
        visible: !card.network && !card.cpu
        radius: Theme.corner
        color: Theme.field
        Rectangle {
            width: parent.width * Math.min(1,card.percent/100)
            height: parent.height
            radius: parent.radius
            color: card.ink
            Behavior on width { NumberAnimation { duration: 250 } }
        }
    }
    Row {
        x: 16; y: 46; spacing: 3
        visible: card.network || card.cpu
        Repeater {
            model: parent.visible ? 41 : 0
            delegate: Item {
                required property int index
                width: 7; height: 25
                readonly property var point: card.stats.history ? card.stats.history[index] : [0,0,0]
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: Math.max(2,25*(card.cpu ? parent.point[0]/100 : (parent.point[1]+parent.point[2])/card.stats.peak || 0))
                    color: height <= 2 ? Theme.muted : card.ink
                    Rectangle {
                        visible: card.network
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 25 * (parent.parent.point[2]/card.stats.peak || 0)
                        color: Theme.green
                    }
                }
            }
        }
    }
    Label {
        x: 16; y: 77; width: parent.width-130
        elide: Text.ElideRight
        text: !card.stats.total ? "Получение данных…" : card.network ?
            (card.stats.links.join(" · ") || "Нет подключения") : card.cpu ?
            "Загрузка процессора" : "Доступно  " + card.size(card.disk ? card.stats.free : card.stats.available)
    }
    Label {
        anchors.right: parent.right
        anchors.rightMargin: 16
        y: 77
        text: card.cpu || card.network ? "за 80 с" : card.disk ? "Раздел  /" : "ОЗУ"
        color: Theme.accent
    }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            if (card.disk) Quickshell.execDetached(["xdg-open","/"])
            else card.api.panelToggle(card.kind)
        }
    }
}
