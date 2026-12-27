import "."
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

PanelWindow {
    id: win

    WlrLayershell.namespace: "quickshell-panel"

    readonly property string wallpapersDir: "file://" + Quickshell.env("HOME") + "/Pictures/Wallpapers"
    property string current: ""
    property string lockCurrent: ""
    property bool lockMode: false
    property bool liveMode: false

    visible: false
    property real cardProgress: 0
    onVisibleChanged: {
        if (visible) cardEntrance.restart()
        else { cardEntrance.stop(); cardProgress = 0 }
    }
    NumberAnimation {
        id: cardEntrance
        target: win; property: "cardProgress"
        from: 0; to: 1; duration: 230; easing.type: Easing.OutCubic
    }
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    exclusiveZone: -1
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    function open() {
        readState.running = true
        readLockState.running = true
        search.clear()
        visible = true
        Qt.callLater(() => { if (win.visible) win.focusSearch() })
    }
    function close() { visible = false }
    function toggle() { visible ? close() : open() }

    function apply(path) {
        setWallProc.command = ["sh", "-c",
            "(pgrep -x awww-daemon >/dev/null || (awww-daemon >/dev/null 2>&1 &)) && sleep 0.2 && " +
            "awww img \"$1\" --transition-type grow --transition-fps 60 --transition-duration 1 && " +
            "mkdir -p \"$HOME/.local/state/quickshell\" && printf '%s' \"$1\" > \"$HOME/.local/state/quickshell/wallpaper-state.txt\"",
            "--", path]
        setWallProc.running = true
        current = path
        close()
    }

    function applyLock(path) {
        setLockProc.command = ["sh", "-c",
            "@@ARCH_HOME@@/.config/hypr/scripts/set-lock-wallpaper.sh \"$1\"",
            "--", path]
        setLockProc.running = true
        lockCurrent = path
        close()
    }

    Process { id: setWallProc }
    Process { id: setLockProc }

    Process {
        id: readState
        command: ["sh", "-c", "cat \"$HOME/.local/state/quickshell/wallpaper-state.txt\" 2>/dev/null"]
        stdout: SplitParser {
            onRead: line => {
                const text = line.trim()
                if (text !== "")
                    win.current = text
            }
        }
    }

    Process {
        id: readLockState
        command: ["sh", "-c", "cat \"$HOME/.local/state/quickshell/lock-wallpaper-state.txt\" 2>/dev/null"]
        stdout: SplitParser {
            onRead: line => {
                const text = line.trim()
                if (text !== "")
                    win.lockCurrent = text
            }
        }
    }

    property var entries: []
    function rebuild() {
        const q=search.text.trim().toLowerCase()
        let rows=[]
        for (let i=0;i<folder.count;i++) {
            const name=folder.get(i,"fileName")
            if (!name || !name.toLowerCase().includes(q)) continue
            const path=folder.get(i,"filePath")
            if (liveMode !== /\.gif$/i.test(name)) continue
            rows.push({path:path,url:folder.get(i,"fileUrl"),title:name.replace(/\.[^.]+$/,"").replace(/_/g," ")})
        }
        entries=rows
        grid.positionViewAtBeginning()
    }
    function choose(path) {
        if (path) lockMode ? applyLock(path) : apply(path)
    }
    FolderListModel {
        id: folder
        folder: win.wallpapersDir + (win.liveMode ? "/Live" : "")
        nameFilters: win.liveMode ? ["*.gif"] : ["*.jpg","*.jpeg","*.png","*.webp"]
        caseSensitive: false
        showDirs: false
        onCountChanged: refresh.restart()
        onStatusChanged: refresh.restart()
        onDataChanged: refresh.restart()
    }
    Timer { id: refresh; interval: 45; onTriggered: win.rebuild() }
    Shortcut { sequence: "Escape"; enabled: win.visible; onActivated: win.close() }
    function focusSearch() {
        search.forceActiveFocus(Qt.ShortcutFocusReason)
        search.selectAll()
    }
    Rectangle {
        anchors.fill: parent
        color: "#99050810"
        MouseArea { anchors.fill: parent; onClicked: win.close() }
    }
    Rectangle {
        id: card
        anchors.verticalCenterOffset: 52 * (1 - win.cardProgress)
        opacity: win.cardProgress
        width: Math.min(parent.width-32,1210)
        height: Math.min(parent.height-40,840)
        anchors.centerIn: parent
        radius: 25
        color: Theme.cardSolid
        border.color: Qt.alpha(Theme.fg,0.16)
        focus: true
        Shortcut {
            sequences: ["Ctrl+F", "Ctrl+А"]
            enabled: win.visible
            onActivated: win.focusSearch()
            onActivatedAmbiguously: win.focusSearch()
        }
        Keys.onPressed: event => {
            if ((event.modifiers & (Qt.ControlModifier | Qt.ShiftModifier | Qt.AltModifier | Qt.MetaModifier)) === Qt.ControlModifier
                    && (event.key === Qt.Key_F || event.key === 0x410 || event.key === 0x430 || event.nativeScanCode === 41)) {
                event.accepted = true
                win.focusSearch()
            }
        }
        Keys.onEscapePressed: win.close()
        MouseArea { anchors.fill: parent }
        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 26
            spacing: 16
            RowLayout {
                Layout.fillWidth: true
                spacing: 12
                Text { text: "Обои"; color: Theme.fg; font.pixelSize: 28; font.bold: true }
                Rectangle {
                    implicitWidth: countText.implicitWidth+18; implicitHeight: 26
                    radius: 13; color: Theme.raised
                    Text { id: countText; anchors.centerIn: parent; text: win.entries.length; font.pixelSize: 13; color: Theme.accent; font.bold: true }
                }
                Item { Layout.fillWidth: true }
                TextField {
                    id: search
                    focus: true
                    Keys.onEscapePressed: win.close()
                    Layout.preferredWidth: Math.min(290,card.width*0.3)
                    implicitHeight: 40
                    leftPadding: 40; rightPadding: 36
                    color: Theme.fg; placeholderTextColor: Theme.muted
                    font.pixelSize: 14; placeholderText: activeFocus ? "Начни вводить название…" : "Поиск по названию"
                    selectionColor: Theme.selected
                    onTextChanged: refresh.restart()
                    onAccepted: { win.rebuild(); if (search.text.trim() && win.entries.length) win.choose(win.entries[0].path) }
                    background: Rectangle {
                        radius: 12; color: Theme.field
                        border.color: search.activeFocus ? Theme.accent : Qt.alpha(Theme.fg,0.1)
                    }
                    Text { x: 14; anchors.verticalCenter: parent.verticalCenter; text: ""; font.family: Theme.font; font.pixelSize: 15; color: Theme.dim }
                    WallpaperChip { visible: !!search.text; anchors.right: parent.right; width: 34; text: "×"; onClicked: search.clear() }
                }
                WallpaperChip { glyph: ""; width: 40; Layout.preferredWidth: 40; Accessible.name: "Закрыть"; onClicked: win.close() }
            }
            RowLayout {
                Layout.fillWidth: true
                Rectangle {
                    implicitHeight: 46; implicitWidth: tabs.implicitWidth+8
                    color: Theme.field; radius: 15
                    Row {
                        id: tabs; anchors.centerIn: parent; spacing: 3
                        Repeater {
                            model: ["Обычные","Живые","Экран блокировки"]
                            WallpaperChip {
                                required property int index
                                required property string modelData
                                text: modelData; glyph: ["","",""][index]
                                chosen: index===(win.lockMode ? 2 : win.liveMode ? 1 : 0)
                                onClicked: {
                                    if (chosen) return
                                    win.entries=[]
                                    win.lockMode=index===2
                                    win.liveMode=index===1
                                    search.clear()
                                    refresh.restart()
                                    Qt.callLater(() => { if (win.visible) win.focusSearch() })
                                }
                            }
                        }
                    }
                }
                Item { Layout.fillWidth: true }
                WallpaperChip {
                    glyph: ""; text: card.width>680 ? "Случайные" : ""
                    enabled: win.entries.length>0; opacity: enabled ? 1 : 0.4
                    onClicked: win.choose(win.entries[Math.floor(Math.random()*win.entries.length)].path)
                }
            }
            GridView {
                id: grid
                Layout.fillWidth: true; Layout.fillHeight: true
                clip: true; boundsBehavior: Flickable.StopAtBounds
                readonly property int columns: win.liveMode ? 2 : Math.max(2,Math.floor(width/280))
                cellWidth: (width-6)/columns
                cellHeight: win.liveMode ? Math.max(180,Math.min(cellWidth*0.58,height/2)) : cellWidth*0.59
                model: win.visible ? win.entries : []
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 6 }
                Text {
                    anchors.centerIn: parent; visible: !grid.count
                    text: folder.status===FolderListModel.Loading ? "Загрузка…" : search.text ? "Ничего не найдено" : "Нет обоев"
                    color: Theme.dim; font.pixelSize: 16
                }
                delegate: Item {
                    required property var modelData
                    id: tile
                    width: grid.cellWidth; height: grid.cellHeight
                    readonly property bool applied: modelData.path===(win.lockMode ? win.lockCurrent : win.current)
                    Rectangle {
                        id: picture
                        anchors.fill: parent; anchors.margins: 7
                        color: Theme.field; clip: true
                        Image {
                            anchors.fill: parent; source: tile.modelData.url
                            sourceSize.width: 460
                            cache: false
                            asynchronous: true; fillMode: Image.PreserveAspectCrop
                            visible: animation.status!==Image.Ready
                            scale: mouse.containsMouse && !win.liveMode ? 1.045 : 1
                            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                        }
                        AnimatedImage {
                            id: animation
                            anchors.fill: parent; fillMode: Image.PreserveAspectCrop
                            source: win.liveMode && mouse.containsMouse && win.visible ? tile.modelData.url : ""
                            cache: false; asynchronous: true
                        }
                        Rectangle {
                            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                            height: Math.min(95,parent.height*0.48)
                            opacity: win.liveMode || mouse.containsMouse || tile.applied ? 1 : 0
                            Behavior on opacity { NumberAnimation { duration: 145 } }
                            gradient: Gradient { GradientStop { position: 0; color: "transparent" } GradientStop { position: 1; color: "#dd090911" } }
                            Text {
                                anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: 16 }
                                text: tile.modelData.title; textFormat: Text.PlainText
                                color: "white"; font.pixelSize: win.liveMode ? 17 : 14; font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }
                        }
                        Rectangle {
                            anchors.fill: parent; anchors.margins: -10; radius: 26
                            color: "transparent"; border.width: 11; border.color: Theme.cardSolid
                        }
                        Rectangle {
                            anchors.fill: parent; radius: 16; color: "transparent"
                            border.width: tile.applied || mouse.containsMouse ? 3 : 1
                            border.color: tile.applied ? Theme.accent : mouse.containsMouse ? Theme.fg : Qt.alpha(Theme.fg,0.12)
                        }
                        Rectangle {
                            visible: tile.applied || win.liveMode
                            x: 13; y: 13; width: 30; height: 30; radius: 15
                            color: tile.applied ? Theme.accent : "#ac11101a"
                            Text { anchors.centerIn: parent; text: tile.applied ? "" : ""; color: tile.applied ? Theme.bg : "white"; font.family: Theme.font; font.pixelSize: 13 }
                        }
                        MouseArea {
                            id: mouse; anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: win.choose(tile.modelData.path)
                        }
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Text {
                    Layout.fillWidth: true; color: Theme.dim; font.pixelSize: 13; elide: Text.ElideRight
                    text: win.liveMode ? "Наведи для просмотра анимации  ·  Нажми, чтобы применить" : win.lockMode ? "Выбери фон экрана блокировки" : "Выбери фон рабочего стола"
                }
                Text { text: "Ctrl + F   Поиск      Esc   Закрыть"; color: Theme.muted; font.pixelSize: 12 }
            }
        }
    }
}
