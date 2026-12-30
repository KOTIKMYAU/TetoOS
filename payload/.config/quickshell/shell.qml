import QtQuick
import QtCore as Core
import Quickshell
import Quickshell.Io

ShellRoot {
    id: root

    property bool dnd: false
    property int volume: 0
    property bool muted: false
    property int brightness: 87

    readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/quickshell"

    /* ---------------------------------------------------------------- */
    /* Панели                                                           */
    /* ---------------------------------------------------------------- */

    function closePanels() {
        settingsPanel.close()
        overview.close()
        launcher.close()
        session.close()
        clipboard.close()
        wallpaper.close()
        cc.close()
        calendar.close()
        resources.close()
    }

    function panelToggle(name) {
        if (["control-center","audio","mic","network","notifications","widgets","player"].includes(name)) {
            const dismiss=cc.visible && cc.page===name
            if (!cc.visible) closePanels()
            if (dismiss) cc.close()
            else cc.open(name)
            return
        }
        if (["memory","cpu","traffic"].includes(name)) {
            if (name==="traffic") name="network"
            const dismiss=resources.visible && resources.page===name
            if (!resources.visible) closePanels()
            resources.page=name
            if (dismiss) resources.close()
            else if (!resources.visible) resources.open()
            return
        }
        const target = name === "launcher" ? launcher
                     : name === "settings" ? settingsPanel
                     : name === "session" ? session
                     : name === "clipboard" ? clipboard
                     : name === "wallpaper" ? wallpaper
                     : name === "calendar" ? calendar
                     : cc
        const wasOpen = target.visible
        closePanels()
        if (!wasOpen)
            target.open()
    }

    function launcherToggle() { panelToggle("launcher") }
    function sessionToggle() { panelToggle("session") }
    function clipboardToggle() { panelToggle("clipboard") }
    function wallpaperToggle() { panelToggle("wallpaper") }
    function controlCenterToggle() { panelToggle("control-center") }
    function calendarToggle() { panelToggle("calendar") }

    function overviewToggle() {
        if (overview.visible) {
            overview.close()
            return
        }
        closePanels()
        overview.open()
    }

    /* ---------------------------------------------------------------- */
    /* Звук                                                             */
    /* ---------------------------------------------------------------- */

    function parseVolume(line) {
        const m = line.match(/Volume:\s*([0-9.]+)/)
        if (!m)
            return
        root.volume = Math.round(parseFloat(m[1]) * 100)
        root.muted = line.indexOf("MUTED") >= 0
    }

    function refreshVolume() {
        volumeProc.running = true
    }

    function setVolume(value) {
        const v = Math.max(0, Math.min(100, Math.round(value)))
        root.volume = v
        root.muted = false
        volSet.command = ["sh", "-c",
            "wpctl set-mute @DEFAULT_AUDIO_SINK@ 0; wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ " + v + "%"]
        volSet.running = true
        osd.show("", "Громкость", v, true)
    }

    function volumeUp() {
        setVolume(root.muted ? 5 : root.volume + 5)
    }

    function volumeDown() {
        setVolume(root.volume - 5)
    }

    function volumeMute() {
        muteProc.running = true
        root.muted = !root.muted
        osd.show(root.muted ? "" : "", root.muted ? "Звук выключен" : "Звук включён", root.muted ? 0 : root.volume, !root.muted)
    }

    /* ---------------------------------------------------------------- */
    /* Яркость                                                          */
    /* ---------------------------------------------------------------- */

    function refreshBrightness() {
        brightGet.running = true
    }

    function parseBrightness(line) {
        const parts = line.trim().split(/\s+/)
        if (parts.length >= 5) {
            const cur = parseInt(parts[3])
            if (!isNaN(cur))
                root.brightness = cur
        }
    }

    function setBrightness(value) {
        const v = Math.max(5, Math.min(100, Math.round(value)))
        root.brightness = v
        brightSet.command = ["ddcutil", "setvcp", "10", v + ""]
        brightSet.running = true
        osd.show("", "Яркость", v, true)
    }

    function brightnessUp() { setBrightness(root.brightness + 5) }
    function brightnessDown() { setBrightness(root.brightness - 5) }

    /* ---------------------------------------------------------------- */
    /* Медиа                                                            */
    /* ---------------------------------------------------------------- */

    function media(action) {
        if (action === "toggle")
            mediaProc.command = ["playerctl", "play-pause"]
        else if (action === "next")
            mediaProc.command = ["playerctl", "next"]
        else if (action === "previous")
            mediaProc.command = ["playerctl", "previous"]
        else if (action === "stop")
            mediaProc.command = ["playerctl", "stop"]
        else
            return
        mediaProc.running = true
        if (action === "toggle")
            mediaInfo.running = true
    }

    function showMediaInfo() {
        mediaInfo.running = true
    }

    /* ---------------------------------------------------------------- */
    /* Уведомления                                                      */
    /* ---------------------------------------------------------------- */

    function notificationClearActive() {
        notif.clearAll()
    }

    function dndToggle() {
        root.dnd = !root.dnd
        osd.show(root.dnd ? "" : "", root.dnd ? "Не беспокоить включено" : "Не беспокоить выключено", 0, false)
    }

    /* ---------------------------------------------------------------- */
    /* Система                                                          */
    /* ---------------------------------------------------------------- */

    function sessionLock() {
        closePanels()
        Quickshell.execDetached(["hyprlock"])
    }

    function networkToggle() {
        misc.command = ["sh", "-c", "nmcli radio wifi toggle"]
        misc.running = true
    }

    function bluetoothToggle() {
        misc.command = ["sh", "-c", "bluetoothctl power toggle"]
        misc.running = true
    }

    function screenshot(mode) {
        closePanels()
        const dir = Quickshell.env("HOME") + "/Pictures/Screenshots"
        const stamp = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
        const file = dir + "/shot-" + stamp + ".png"
        // Only one capture at a time: spamming the shortcut used to stack
        // multiple slurp/satty overlays and made the screen wash out.
        const lock = "exec 9>\"${XDG_RUNTIME_DIR:-/tmp}/quickshell-screenshot.lock\"; " +
                     "flock -n 9 || exit 0; "
        if (mode === "fullscreen") {
            Quickshell.execDetached(["sh", "-c",
                lock + "mkdir -p \"$1\" && grim \"$2\" && wl-copy --type image/png < \"$2\" 9>&- && " +
                "notify-send -i \"$2\" 'Скриншот' 'Сохранён: '\"$2\"", "--", dir, file])
        } else if (mode === "region") {
            Quickshell.execDetached(["sh", "-c",
                lock + "g=$(timeout 120 slurp) || exit 0; mkdir -p \"$1\" && grim -g \"$g\" \"$2\" && " +
                "wl-copy --type image/png < \"$2\" 9>&- && notify-send -i \"$2\" 'Скриншот области' 'Сохранён: '\"$2\"",
                "--", dir, file])
        } else if (mode === "annotate") {
            Quickshell.execDetached(["sh", "-c",
                lock + "g=$(timeout 120 slurp) || exit 0; grim -g \"$g\" - | " +
                "satty --filename - --actions-on-enter save-to-clipboard --early-exit copy"])
        } else {
            return
        }
    }

    /* ---------------------------------------------------------------- */
    /* Процессы                                                         */
    /* ---------------------------------------------------------------- */

    Process {
        id: volumeProc
        command: ["wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@"]
        stdout: SplitParser {
            onRead: line => root.parseVolume(line)
        }
        onExited: running = false
    }

    Process {
        id: volSet
        onExited: root.refreshVolume()
    }

    Process {
        id: muteProc
        command: ["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"]
        onExited: root.refreshVolume()
    }

    Process {
        id: brightGet
        command: ["ddcutil", "getvcp", "10", "--brief"]
        stdout: SplitParser {
            onRead: line => root.parseBrightness(line)
        }
        onExited: running = false
    }

    Process { id: brightSet }

    Process { id: mediaProc }

    Process {
        id: mediaInfo
        command: ["playerctl", "metadata", "--format", "{{artist}} — {{title}}"]
        stdout: SplitParser {
            onRead: line => {
                const text = line.trim()
                if (text !== "" && text !== " — ")
                    osd.show("", text, 0, false)
            }
        }
        onExited: running = false
    }

    Process { id: misc }

    Process {
        id: restoreWall
        command: ["sh", "-c",
            "sf=\"$HOME/.local/state/quickshell/wallpaper-state.txt\"; " +
            "f=\"\"; [ -s \"$sf\" ] && f=$(cat \"$sf\"); " +
            "if [ ! -s \"$f\" ]; then f=$(find \"$HOME/Pictures/Wallpapers\" -maxdepth 1 -type f \\( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \\) | head -n1); fi; " +
            "if [ -n \"$f\" ]; then pgrep -x awww-daemon >/dev/null || (awww-daemon >/dev/null 2>&1 &); " +
            "sleep 0.4; awww img \"$f\" --transition-type fade --transition-duration 1 && " +
            "mkdir -p \"$HOME/.local/state/quickshell\" && printf '%s' \"$f\" > \"$sf\"; fi"]
    }

    Timer {
        interval: 4000
        running: true
        repeat: true
        onTriggered: root.refreshVolume()
    }

    Component.onCompleted: {
        root.refreshVolume()
        root.refreshBrightness()
        restoreWall.running = true
    }

    /* ---------------------------------------------------------------- */
    /* Компоненты                                                       */
    /* ---------------------------------------------------------------- */

    Notif {
        id: notif
        dnd: root.dnd
    }

    Launcher {
        id: launcher
        onAddAppImage: { root.panelToggle("settings"); settingsPanel.selectPage(10) }
    }

    Core.Settings {
        id: widgetSettings
        location: Qt.resolvedUrl("desktop-widgets.ini")
        property string widgetLayout: "{}"
        property bool weather: true
        property bool media: true
        property bool clock: true
        property bool quickActions: true
        property bool memory: true
        property bool cpu: false
        property bool storage: false
        property bool traffic: false
    }

    ControlCenter {
        id: cc
        onDeviceSettings: section => { root.panelToggle("settings"); settingsPanel.selectPage(section) }
        api: root
        notif: notif
        widgetCatalog: desktopWidgets.widgets
        widgetPreferences: widgetSettings
    }

    ClipboardMenu { id: clipboard }

    SessionMenu { id: session }

    WallpaperMenu { id: wallpaper }

    CalendarMenu { id: calendar }
    ResourceMenu {
        id: resources
        onOpenNetwork: { root.panelToggle("settings"); settingsPanel.selectPage(0) }
    }

    Osd { id: osd }

    Process {
        id: capsLockMonitor
        property string previousState: ""

        command: ["python3", Quickshell.env("HOME") + "/.config/quickshell/scripts/caps-lock.py"]
        running: true
        stdout: SplitParser {
            onRead: state => {
                if (state !== "0" && state !== "1")
                    return
                if (capsLockMonitor.previousState !== "" && capsLockMonitor.previousState !== state)
                    osd.show("⇪", "Caps Lock", state === "1" ? 100 : 0, false, true)
                capsLockMonitor.previousState = state
            }
        }
    }

    ScreenTranslation { id: screenTranslation }

    Overview { id: overview }

    DesktopWidgets {
        id: desktopWidgets
        api: root
        widgetPreferences: widgetSettings
    }

    /* ---------------------------------------------------------------- */
    /* IPC                                                              */
    /* ---------------------------------------------------------------- */

    SystemSettings {
        id: settingsPanel
        host: root
        onWallpaperRequested: {
            settingsPanel.close()
            Qt.callLater(() => wallpaper.open())
        }
    }

    IpcHandler {
        target: "shell"

        function panelToggle(name: string) { root.panelToggle(name) }

        function launcherToggle() { root.launcherToggle() }
        function sessionToggle() { root.sessionToggle() }
        function clipboardToggle() { root.clipboardToggle() }
        function wallpaperToggle() { root.wallpaperToggle() }
        function controlCenterToggle() { root.controlCenterToggle() }
        function calendarToggle() { root.calendarToggle() }
        function overviewToggle() { root.overviewToggle() }

        function notificationClearActive() { root.notificationClearActive() }
        function dndToggle() { root.dndToggle() }

        function volume(action: string) {
            if (action === "up") root.volumeUp()
            else if (action === "down") root.volumeDown()
            else if (action === "mute") root.volumeMute()
            else if (action === "set") root.refreshVolume()
        }

        function volumeUp() { root.volumeUp() }
        function volumeDown() { root.volumeDown() }
        function volumeMute() { root.volumeMute() }
        function setVolume(value: string) { root.setVolume(value) }

        function brightness(action: string) {
            if (action === "up") root.brightnessUp()
            else if (action === "down") root.brightnessDown()
        }

        function brightnessUp() { root.brightnessUp() }
        function brightnessDown() { root.brightnessDown() }

        function media(action: string) { root.media(action) }
        function showMediaInfo() { root.showMediaInfo() }

        function showTranslation(output: string, x: string, y: string, height: string, message: string) {
            screenTranslation.show(output, x, y, height, message)
        }
        function hideTranslation() { screenTranslation.visible = false }

        function screenshot(mode: string) { root.screenshot(mode) }
        function wallpaperSet(path: string) { wallpaper.apply(path) }
        function sessionLock() { root.sessionLock() }
        function networkToggle() { root.networkToggle() }
        function bluetoothToggle() { root.bluetoothToggle() }
    }
}
