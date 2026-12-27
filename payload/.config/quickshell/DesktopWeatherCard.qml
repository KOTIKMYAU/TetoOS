import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

Item {
    id: root

    implicitWidth: 540
    implicitHeight: 226

    property var weatherData: null
    property bool refreshing: false

    readonly property var current: weatherData ? weatherData.current : null
    readonly property var today: weatherData ? weatherData.today : null
    readonly property var hours: (weatherData && weatherData.hourly) ? weatherData.hourly : []
    readonly property string weatherScript: Quickshell.env("HOME") + "/.config/quickshell/scripts/weather.py"

    function roundTemp(value) {
        if (value === null || value === undefined || isNaN(value))
            return null
        const rounded = Math.round(value)
        return rounded === 0 ? 0 : rounded
    }

    function temp(value) {
        const rounded = roundTemp(value)
        return rounded === null ? "--°" : rounded + "°"
    }

    function icon(kind) {
        switch (kind) {
        case "sun": return "\uf185"
        case "sun-cloud": return "\uf0c2"
        case "cloud": return "\uf0c2"
        case "fog": return "\uf0c2"
        case "drizzle": return "\uf0e9"
        case "rain": return "\uf0e9"
        case "snow": return "\uf2dc"
        case "storm": return "\uf0e7"
        default: return "\uf0c2"
        }
    }

    function refresh() {
        if (weatherProcess.running)
            return
        refreshing = true
        weatherProcess.running = true
    }

    Process {
        id: weatherProcess
        command: ["python3", root.weatherScript]
        stdout: SplitParser {
            onRead: line => {
                try {
                    const parsed = JSON.parse(line)
                    if (parsed && (parsed.current || parsed.error))
                        root.weatherData = parsed
                } catch (error) {
                    console.log("desktop weather: cannot parse output:", error)
                }
                root.refreshing = false
            }
        }
        onExited: root.refreshing = false
    }

    Timer {
        interval: 900000
        running: true
        repeat: true
        onTriggered: root.refresh()
    }

    Component.onCompleted: root.refresh()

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

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.RightButton
            onClicked: root.refresh()
        }

        Column {
            anchors.fill: parent
            anchors.margins: 18
            spacing: 10

            Row {
                width: parent.width
                spacing: 14

                Rectangle {
                    width: 60
                    height: 60
                    radius: Theme.corner
                    color: Theme.selected
                    border.width: 1
                    border.color: Theme.borderStrong

                    Text {
                        anchors.centerIn: parent
                        text: root.icon(root.current ? root.current.kind : "cloud")
                        color: Theme.accent
                        font.family: Theme.font
                        font.pixelSize: 28
                    }
                }

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 0

                    Text {
                        text: root.temp(root.current ? root.current.temp : null)
                        color: Theme.fg
                        font.family: Theme.font
                        font.pixelSize: 42
                        font.bold: true
                    }

                    Text {
                        width: 340
                        text: root.current
                              ? root.current.description
                              : (root.weatherData && root.weatherData.error ? "Нет данных" : "Загрузка…")
                        color: Theme.dim
                        font.family: Theme.font
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }
                }
            }

            Text {
                width: parent.width
                text: {
                    if (!root.weatherData)
                        return "Загружаю прогноз…"
                    if (root.weatherData.error || !root.weatherData.current)
                        return "Не удалось получить погоду"
                    const high = root.temp(root.today ? root.today.max : null)
                    const low = root.temp(root.today ? root.today.min : null)
                    return "Макс: " + high + "   Мин: " + low + "   ·   " + (root.weatherData.city || "")
                }
                color: Theme.muted
                font.family: Theme.font
                font.pixelSize: 11
                elide: Text.ElideRight
            }

            Row {
                width: parent.width
                spacing: 6

                Repeater {
                    model: root.hours

                    delegate: Rectangle {
                        required property var modelData
                        required property int index

                        width: (parent.width - 5 * 6) / 6
                        height: 88
                        radius: Theme.corner
                        color: index === 0 ? Theme.selected : Theme.raised
                        border.width: 1
                        border.color: index === 0 ? Theme.borderStrong : Theme.raised

                        Column {
                            anchors.centerIn: parent
                            spacing: 4

                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.time
                                color: index === 0 ? Theme.fg : Theme.muted
                                font.family: Theme.font
                                font.pixelSize: 10
                            }

                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: root.icon(modelData.kind)
                                color: index === 0 ? Theme.accent : Theme.mauve
                                font.family: Theme.font
                                font.pixelSize: 19
                            }

                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: root.temp(modelData.temp)
                                color: index === 0 ? Theme.fg : Theme.dim
                                font.family: Theme.font
                                font.pixelSize: 13
                                font.bold: true
                            }
                        }
                    }
                }
            }
        }
    }
}
