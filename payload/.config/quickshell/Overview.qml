import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

/* Обзор рабочих столов в духе niri: экран отдаляется, рабочие столы
   выстраиваются вертикальной лентой. Колесо/стрелки — выбор,
   Enter или клик — переход, Esc — закрыть. */
PanelWindow {
    id: root

    WlrLayershell.namespace: "quickshell-overview"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    exclusiveZone: -1
    visible: false

    property bool closing: false
    property bool pendingOpen: false
    property bool captureAfterOpen: false
    property var workspaces: []
    property int selected: 0
    property int shotVersion: 0
    property string lastOpenName: ""
    property string captureName: ""
    property string lastShotName: ""
    property double lastShotAt: 0

    readonly property string snapDir: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/quickshell-overview"
    readonly property real cardW: Math.min(900, width * 0.36)
    readonly property real cardH: cardW * 9 / 16

    /* ------------------------------------------------------------ */
    /* Данные                                                       */
    /* ------------------------------------------------------------ */

    function safeName(name) {
        return (name && name.length > 0 ? name : "0").replace(/[^A-Za-z0-9._-]/g, "_")
    }

    function thumbSource(name) {
        return "file://" + snapDir + "/ws-" + safeName(name) + ".png?v=" + shotVersion
    }

    function refresh() {
        const src = Hyprland.workspaces.values
        const out = []
        for (let i = 0; i < src.length; i++) {
            const w = src[i]
            if (!w || w.name.indexOf("special:") === 0)
                continue
            const wins = []
            const tops = w.toplevels ? w.toplevels.values : []
            for (let j = 0; j < tops.length; j++) {
                const t = tops[j]
                const cls = (t.lastIpcObject && t.lastIpcObject.class) ? t.lastIpcObject.class : ""
                wins.push({ cls: cls, title: t.title || "" })
            }
            const num = Number(w.name)
            out.push({
                ws: w,
                name: w.name,
                ord: isNaN(num) ? 10000 + i : num,
                wins: wins,
                focused: w.focused
            })
        }
        out.sort((a, b) => a.ord - b.ord)
        workspaces = out
        selected = 0
        for (let i = 0; i < out.length; i++) {
            if (out[i].focused) {
                selected = i
                break
            }
        }
    }

    /* ------------------------------------------------------------ */
    /* Открытие и закрытие                                          */
    /* ------------------------------------------------------------ */

    function open() {
        if (visible)
            return
        if (pendingOpen)
            return
        pendingOpen = true
        tryOpen()
    }

    function toggle() {
        if (visible) {
            if (!closing)
                close()
            return
        }
        open()
    }

    function tryOpen() {
        if (!pendingOpen)
            return
        if (cap.running) {
            retryTimer.restart()
            return
        }
        refresh()

        // Не снимаем один и тот же стол дважды подряд: свежий автоснимок
        // (он делается после каждого переключения) уже есть.
        const fw = Hyprland.focusedWorkspace
        if (!cap.running && fw && lastShotName === fw.name && (Date.now() - lastShotAt) < 2500) {
            lastOpenName = fw.name
            beginOpen()
            return
        }

        captureCurrent(true)
    }

    function beginOpen() {
        pendingOpen = false
        autoCapTimer.stop()
        refresh()

        const name = lastOpenName
        backdrop.source = name.length > 0 ? thumbSource(name) : ""
        backdrop.opacity = 1
        backdrop.scale = 1

        whole.opacity = 1
        content.opacity = 0
        content.scale = 0.965
        closing = false
        visible = true
        closeTimer.stop()
        Qt.callLater(() => keyCatcher.forceActiveFocus())
        openAnim.restart()
    }

    function close() {
        if (!visible || closing)
            return
        closing = true
        openAnim.stop()
        closeAnim.restart()
    }

    function move(delta) {
        if (workspaces.length === 0)
            return
        selected = Math.max(0, Math.min(workspaces.length - 1, selected + delta))
    }

    function activate(index) {
        if (index < 0 || index >= workspaces.length)
            return
        selected = index
        const entry = workspaces[index]
        close()
        if (entry.ws && !entry.focused)
            entry.ws.activate()
    }

    /* ------------------------------------------------------------ */
    /* Снимки                                                       */
    /* ------------------------------------------------------------ */

    function captureCurrent(forOpen) {
        if (cap.running)
            return
        if (!forOpen && (visible || pendingOpen || closing))
            return
        const fw = Hyprland.focusedWorkspace
        if (!fw) {
            lastOpenName = ""
            if (forOpen)
                beginOpen()
            return
        }
        lastOpenName = fw.name
        captureName = fw.name
        captureAfterOpen = forOpen
        const file = snapDir + "/ws-" + safeName(fw.name) + ".png"
        const mon = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
        // Пишем через временный файл и переименовываем атомарно, чтобы
        // QML никогда не прочитал недописанный PNG.
        cap.command = ["sh", "-c",
            "mkdir -p -- \"$1\" && if [ -n \"$2\" ]; then grim -o \"$2\" \"$3.tmp\"; else grim \"$3.tmp\"; fi && mv -f -- \"$3.tmp\" \"$3\"",
            "sh", snapDir, mon, file]
        cap.running = true
    }

    function scheduleAutoCapture() {
        if (visible || pendingOpen || !Hyprland.focusedWorkspace)
            return
        autoCapTimer.restart()
    }

    Process {
        id: cap
        onExited: {
            root.lastShotName = root.captureName
            root.lastShotAt = Date.now()
            root.shotVersion++
            if (root.captureAfterOpen) {
                root.captureAfterOpen = false
                root.beginOpen()
            }
        }
    }

    Timer {
        id: retryTimer
        interval: 90
        onTriggered: root.tryOpen()
    }

    Timer {
        id: autoCapTimer
        interval: 800
        onTriggered: {
            if (!root.visible && !root.pendingOpen)
                root.captureCurrent(false)
        }
    }

    Timer {
        id: closeTimer
        interval: 200
        onTriggered: {
            root.visible = false
            backdrop.source = ""
            root.workspaces = []
            root.closing = false
            root.scheduleAutoCapture()
        }
    }

    Connections {
        target: Hyprland
        function onFocusedWorkspaceChanged() { root.scheduleAutoCapture() }
    }

    /* ------------------------------------------------------------ */
    /* Анимации                                                     */
    /* ------------------------------------------------------------ */

    ParallelAnimation {
        id: openAnim
        NumberAnimation {
            target: backdrop; property: "opacity"
            from: 1; to: 0; duration: 340; easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: backdrop; property: "scale"
            from: 1; to: 0.9; duration: 400; easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: content; property: "opacity"
            from: 0; to: 1; duration: 280; easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: content; property: "scale"
            from: 0.965; to: 1; duration: 330; easing.type: Easing.OutCubic
        }
    }

    ParallelAnimation {
        id: closeAnim
        NumberAnimation {
            target: whole; property: "opacity"
            from: 1; to: 0; duration: 190; easing.type: Easing.InCubic
        }
        NumberAnimation {
            target: content; property: "scale"
            from: 1; to: 1.015; duration: 190; easing.type: Easing.InCubic
        }
        onFinished: closeTimer.restart()
    }

    /* ------------------------------------------------------------ */
    /* Интерфейс                                                    */
    /* ------------------------------------------------------------ */

    Item {
        id: whole
        anchors.fill: parent
        opacity: 1

        Rectangle {
            anchors.fill: parent
            color: Qt.alpha(Theme.bg, 0.95)
        }

        Image {
            id: backdrop
            anchors.fill: parent
            fillMode: Image.PreserveAspectCrop
            asynchronous: false
            cache: false
            opacity: 0
            scale: 1
        }

        MouseArea {
            id: keyCatcher
            anchors.fill: parent
            focus: true
            hoverEnabled: false
            onClicked: root.close()
            onWheel: wheel => {
                wheel.accepted = true
                root.move(wheel.angleDelta.y < 0 ? 1 : -1)
            }

            Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape) {
                    root.close()
                    event.accepted = true
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    root.activate(root.selected)
                    event.accepted = true
                } else if (event.key === Qt.Key_Up) {
                    root.move(-1)
                    event.accepted = true
                } else if (event.key === Qt.Key_Down) {
                    root.move(1)
                    event.accepted = true
                } else if (event.key === Qt.Key_Tab) {
                    root.move((event.modifiers & Qt.ShiftModifier) ? -1 : 1)
                    event.accepted = true
                }
            }
        }

        Item {
            id: content
            anchors.fill: parent
            opacity: 0
            scale: 1

            Column {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 30
                spacing: 3

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "Рабочие столы"
                    color: Theme.fg
                    font.family: Theme.font
                    font.pixelSize: 26
                    font.bold: true
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "Экран отдалился — выбери, куда перейти"
                    color: Theme.muted
                    font.family: Theme.font
                    font.pixelSize: 13
                }
            }

            Item {
                id: viewport
                anchors { left: parent.left; right: parent.right; top: parent.top; bottom: parent.bottom }
                anchors.topMargin: 108
                anchors.bottomMargin: 90
                clip: true

                Column {
                    id: strip
                    x: (viewport.width - root.cardW) / 2
                    y: viewport.height / 2 - (root.selected * (root.cardH + spacing) + root.cardH / 2)
                    spacing: 22
                    Behavior on y { NumberAnimation { duration: 230; easing.type: Easing.OutCubic } }

                    Repeater {
                        model: root.workspaces

                        delegate: Item {
                            id: cardRoot
                            width: root.cardW
                            height: root.cardH

                            readonly property bool isSelected: root.selected === index
                            readonly property var entry: modelData
                            readonly property bool hovered: hover.containsMouse

                            scale: isSelected ? 1 : (hovered ? 0.975 : 0.95)
                            opacity: isSelected ? 1 : 0.72

                            Behavior on scale { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
                            Behavior on opacity { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }

                            Rectangle {
                                anchors.fill: parent
                                anchors.margins: -4
                                radius: Theme.corner
                                color: "transparent"
                                border.width: 3
                                border.color: Theme.selected
                                visible: cardRoot.isSelected
                            }

                            Rectangle {
                                anchors.fill: parent
                                radius: Theme.corner
                                color: Theme.field
                                border.width: cardRoot.isSelected ? 2 : 1
                                border.color: cardRoot.isSelected
                                    ? Theme.accent
                                    : (cardRoot.entry.focused ? Theme.borderStrong : "#30ffffff")
                                clip: true

                                Rectangle {
                                    anchors.fill: parent
                                    radius: Theme.corner
                                    z: -1
                                    gradient: Gradient {
                                        GradientStop { position: 0.0; color: Theme.raised }
                                        GradientStop { position: 1.0; color: Theme.field }
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        anchors.verticalCenterOffset: -18
                                        text: cardRoot.entry.name
                                        color: "#16ffffff"
                                        font.family: Theme.font
                                        font.pixelSize: 132
                                        font.bold: true
                                    }

                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        anchors.bottom: parent.bottom
                                        anchors.bottomMargin: 74
                                        width: parent.width - 48
                                        horizontalAlignment: Text.AlignHCenter
                                        elide: Text.ElideRight
                                        text: {
                                            if (cardRoot.entry.wins.length === 0)
                                                return "Пусто"
                                            const classes = []
                                            for (let i = 0; i < cardRoot.entry.wins.length && i < 5; i++)
                                                classes.push(cardRoot.entry.wins[i].cls || "окно")
                                            return classes.join("   ·   ")
                                        }
                                        color: Qt.alpha(Theme.dim, 0.6)
                                        font.family: Theme.font
                                        font.pixelSize: 12
                                    }
                                }

                                Image {
                                    id: shot
                                    anchors.fill: parent
                                    source: root.thumbSource(cardRoot.entry.name)
                                    sourceSize.width: 960
                                    sourceSize.height: 540
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    cache: false
                                    visible: status === Image.Ready
                                }

                                Rectangle {
                                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                                    height: 62
                                    gradient: Gradient {
                                        GradientStop { position: 0.0; color: Qt.alpha(Theme.field, 0) }
                                        GradientStop { position: 0.55; color: Qt.alpha(Theme.field, 0.7) }
                                        GradientStop { position: 1.0; color: Qt.alpha(Theme.field, 0.9) }
                                    }
                                }

                                Text {
                                    anchors {
                                        left: parent.left; bottom: parent.bottom
                                        leftMargin: 16; bottomMargin: 13
                                    }
                                    text: "Рабочий стол " + cardRoot.entry.name
                                    color: Theme.fg
                                    font.family: Theme.font
                                    font.pixelSize: 15
                                    font.bold: true
                                }

                                Text {
                                    anchors {
                                        right: parent.right; bottom: parent.bottom
                                        rightMargin: 16; bottomMargin: 13
                                    }
                                    text: "Окон: " + cardRoot.entry.wins.length
                                    color: Theme.muted
                                    font.family: Theme.font
                                    font.pixelSize: 12
                                }

                                Rectangle {
                                    visible: cardRoot.entry.focused
                                    anchors { top: parent.top; right: parent.right; margins: 12 }
                                    height: 22
                                    width: 82
                                    radius: Theme.corner
                                    color: Theme.selected
                                    border.width: 1
                                    border.color: Theme.borderStrong

                                    Text {
                                        anchors.centerIn: parent
                                        text: "ТЕКУЩИЙ"
                                        color: Theme.accent
                                        font.family: Theme.font
                                        font.pixelSize: 9
                                        font.bold: true
                                    }
                                }

                                MouseArea {
                                    id: hover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.activate(index)
                                    onWheel: wheel => {
                                        wheel.accepted = true
                                        root.move(wheel.angleDelta.y < 0 ? 1 : -1)
                                    }
                                }
                            }
                        }
                    }
                }

                Rectangle {
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    height: 64
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: Theme.bg }
                        GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0) }
                    }
                }

                Rectangle {
                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                    height: 64
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: Qt.alpha(Theme.bg, 0) }
                        GradientStop { position: 1.0; color: Theme.bg }
                    }
                }
            }

            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 28
                height: 30
                width: hint.width + 26
                radius: Theme.corner
                color: "#3dffffff"
                border.width: 1
                border.color: "#18ffffff"

                Text {
                    id: hint
                    anchors.centerIn: parent
                    text: "↑↓ / колесо — выбор   ·   Enter или клик — перейти   ·   Esc — закрыть"
                    color: Theme.dim
                    font.family: Theme.font
                    font.pixelSize: 12
                }
            }
        }
    }
}
