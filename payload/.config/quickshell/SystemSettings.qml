import "."
import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

PanelWindow {
    id: win
    required property var host
    signal wallpaperRequested()
    WlrLayershell.namespace: "quickshell-panel"
    anchors { top: true; bottom: true; left: true; right: true }
    exclusiveZone: -1
    focusable: true
    visible: false
    color: "transparent"
    readonly property var names: ["Сеть", "Bluetooth", "Звук", "Экран", "Мышь и курсор", "Уведомления", "Приложения", "Главная", "О системе", "Оформление", "AppImage"]
    readonly property var keys: ["net","bt","audio","screen","mouse","alerts","defaults","home","about","theme","appimage"]
    readonly property var icons: ["󰤨","󰂯","󰕾","󰍹","󰍽","󰂚","󰀻","󰋜","󰋼","󰏘","󰏗"]
    readonly property var hints: ["Wi-Fi, Ethernet и сохранённые подключения","Поиск и подключение устройств","Громкость, микрофон и микшер","Яркость, мониторы и обои","Кнопки мыши, чувствительность и прокрутка","Режим «Не беспокоить»","Браузер, терминал и другие приложения по умолчанию","","Версия TetoOS, обновления и характеристики","Цвет темы, палитра и подбор по обоям","Добавление приложений в поиск и удаление ярлыков"]
    readonly property var sections: [0,1,2,3,9,4,5,6,10,8]
    property int page: 7
    property real reveal: 0
    NumberAnimation { id: enter; target: win; property: "reveal"; from: 0; to: 1; duration: 230; easing.type: Easing.OutCubic }
    function matches(i) {
        const words=i===10 ? " добавить ярлык файл аппимедж" : i===9 ? " цвета акцент тема hex персонализация" : i===6 ? " почта музыка видео изображения фото pdf файловый менеджер текстовый редактор" : i===8 ? " обновить обновление проверка процессор память ядро компьютер диск github arch linux" : ""
        return (names[i]+" "+hints[i]+" "+keys[i]+words).toLowerCase().includes(search.text.trim().toLowerCase())
    }
    Shortcut {
        sequence: "Escape"
        enabled: win.visible
        context: Qt.WindowShortcut
        onActivated: win.close()
    }
    property var settingsData: ({})
    property string notice: ""
    property string ssid: ""
    function open() { search.clear(); selectPage(7); reveal=0; visible=true; enter.restart()
        card.forceActiveFocus(); host.refreshBrightness(); host.refreshVolume() }
    function close() { enter.stop(); visible=false; password.clear(); ssid="" }
    function selectPage(i) {
        appList.expanded=""
        settingsData={}; page=i; notice=""; ssid=""; password.clear(); scroll.contentY=0
        if (i===4 || !worker.running) request([])
    }
    function request(args) {
        if (page===4) {
            if (mouseWorker.running) return
            notice=""
            mouseWorker.command=["/usr/bin/python3",Quickshell.shellDir+"/scripts/settings.py","mouse"].concat(args)
            mouseWorker.running=true
            return
        }
        if (worker.running || page===5 || page===7 || page===9 || page===10) return
        notice=""
        worker.section=page
        worker.installing=page===8 && args[0]==="install"
        worker.joining=args[0]==="join"
        worker.stdinEnabled=worker.joining
        worker.command=page===8
            ? (worker.installing ? ["systemd-run","--user","--quiet","--collect","--wait","--pipe"] : [])
                .concat(["/usr/bin/python3","-B",Quickshell.shellDir+"/scripts/system_info.py"],args)
            : page===6
            ? ["python3",Quickshell.shellDir+"/scripts/default_apps.py"].concat(args)
            : ["python3",Quickshell.shellDir+"/scripts/settings.py",keys[page]].concat(args)
        worker.running=true
    }
    property var previews: []
    property var cursorThemes: []
    property string mouseError: ""
    Process {
        id: mouseWorker
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const result=JSON.parse(text)
                    if (result.error) throw new Error(result.error)
                    const v=result.data.values
                    const themes=result.data.themes
                    if (v.length<5 || !themes.length) throw new Error("Проверь mouse-panel.conf и установленные темы")
                    win.previews=result.data.previews || []
                    win.cursorThemes=themes
                    themeBox.currentIndex=Math.max(0,themes.indexOf(v[0]))
                    Qt.callLater(()=>themeBox.positionViewAtIndex(themeBox.currentIndex,GridView.Contain))
                    size.value=Number(v[1])
                    speed.value=Number(v[2])
                    accel.checked=v[3]==="adaptive"
                    natural.checked=v[4]==="true"
                    buttons.rightPrimary=v[5]==="true"
                    win.mouseError=""
                    if (win.page===4) win.notice=result.msg || ""
                } catch(e) { win.mouseError="Не удалось загрузить параметры мыши. "+e.message }
            }
        }
    }
    Process {
        id: worker
        property int section
        property bool joining
        property bool installing
        onStarted: if (joining) { write(password.text+"\n"); stdinEnabled=false; password.clear() }
        stdout: StdioCollector {
            onStreamFinished: {
                if (worker.section!==win.page) return
                try {
                    const result=JSON.parse(text)
                    win.notice=result.error || result.msg || ""
                    if (!result.data) return
                    win.settingsData=result.data
                    win.ssid=""
                } catch(e) { win.notice="Не удалось прочитать настройки" }
            }
        }
        onExited: if (section!==win.page && win.page!==4 && win.visible) Qt.callLater(()=>win.request([]))
    }
    Rectangle { anchors.fill: parent; color: "#60000000"; MouseArea { anchors.fill: parent; onClicked: win.close() } }
    Rectangle {
        id: card
        anchors.centerIn: parent
        width: Math.min(1160,win.width-32); height: Math.min(820,win.height-32)
        opacity: win.reveal
        anchors.verticalCenterOffset: 52*(1-win.reveal)
        color: Theme.cardSolid; radius: 16; border.color: Theme.border
        focus: true
        Keys.onEscapePressed: win.close()
        MouseArea { anchors.fill: parent }
        Column {
            x: 15; y: 24; width: 204; spacing: 5
            SettingsLabel { text: "TetoOS"; color: Theme.accent; leftPadding: 8; font.pixelSize: 24; font.bold: true; height: 44 }
            TextField {
                id: search
                width: parent.width; height: 38; leftPadding: 12
                placeholderText: "Найти параметр"; placeholderTextColor: Theme.dim
                color: Theme.fg; font.pixelSize: 14
                background: Rectangle {
                    color: Theme.field; radius: 6
                    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 2; color: search.activeFocus ? Theme.accent : Theme.border }
                }
                onTextEdited: win.selectPage(7)
                onAccepted: {
                    for (const i of win.sections) if (win.matches(i)) { win.selectPage(i); card.forceActiveFocus(); break }
                }
            }
            Item { width: 1; height: 8 }
            Repeater {
                model: [7].concat(win.sections)
                Button {
                    id: nav
                    required property int modelData
                    width: parent.width; height: Math.min(42, Math.max(26, Math.floor((card.height-154)/11)-5))
                    onClicked: { search.clear(); win.selectPage(modelData) }
                    background: Rectangle {
                        radius: 7
                        color: win.page===nav.modelData ? Theme.selected : nav.hovered ? Theme.raised : "transparent"
                        Rectangle { visible: win.page===nav.modelData; anchors.verticalCenter: parent.verticalCenter; width: 3; height: 21; radius: 2; color: Theme.accent }
                    }
                    contentItem: Row {
                        spacing: 11
                        Text { width: 28; height: parent.height; verticalAlignment: Text.AlignVCenter; horizontalAlignment: Text.AlignHCenter; font.family: Theme.font; font.pixelSize: 19; color: Theme.accent; text: win.icons[nav.modelData] }
                        Text { height: parent.height; verticalAlignment: Text.AlignVCenter; font.pixelSize: 14; color: Theme.fg; text: win.names[nav.modelData] }
                    }
                }
            }
        }
        SettingsLabel { x: 28; y: parent.height-44; width: 180; text: "Esc   Закрыть"; color: Theme.dim }
        Rectangle { x: 234; width: 1; height: parent.height; color: Theme.border }
        Item {
            anchors.fill: parent; anchors.leftMargin: 258; anchors.margins: 24
            SettingsLabel { text: win.page===7 && search.text.trim() ? "Результаты поиска" : win.page===6 ? "Приложения по умолчанию" : win.names[win.page]; font.pixelSize: 26; font.bold: true; width: parent.width-170 }
            SettingsLabel {
                y: 38; width: parent.width-175; font.pixelSize: 13; color: Theme.dim
                text: win.page===7 ? "Параметры рабочего стола и устройств" : win.hints[win.page]
                maximumLineCount: 2; elide: Text.ElideRight
            }
            SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  anchors.right: parent.right; visible: win.page!==7 && win.page!==8 && win.page!==9 && win.page!==10; anchors.rightMargin: 50; width: 114; text: "Обновить"; onClicked: win.selectPage(win.page) }
            SettingsAction { anchors.right: parent.right; width: 42; text: "×"; enabled: true; onClicked: win.close() }
            SettingsLabel { id: status; anchors.bottom: parent.bottom; color: Theme.dim; text: worker.running && worker.section===win.page ? "Выполняется…" : win.notice; maximumLineCount: 3; elide: Text.ElideRight }
            Flickable {
                id: scroll
                anchors.fill: parent; anchors.topMargin: 84; anchors.bottomMargin: status.height+12
                clip: true; contentHeight: body.height; boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {}
                Column {
                    id: body
                    width: parent.width-14; spacing: 12
                    Grid {
                        id: homeGrid; visible: win.page===7; width: parent.width; columns: width>=690 ? 2 : 1; spacing: 14
                        Repeater {
                            model: win.sections
                            Button {
                                id: tile
                                required property int modelData
                                visible: win.matches(modelData)
                                width: (homeGrid.width-(homeGrid.columns-1)*homeGrid.spacing)/homeGrid.columns; height: 110
                                onClicked: { win.selectPage(tile.modelData); card.forceActiveFocus() }
                                background: Rectangle {
                                    radius: 15; color: tile.hovered ? Theme.hover : Theme.raised
                                    border.color: Qt.alpha(Theme.fg,0.07)
                                    Behavior on color { ColorAnimation { duration: 110 } }
                                }
                                contentItem: Item {
                                    Rectangle {
                                        x: 8; anchors.verticalCenter: parent.verticalCenter
                                        width: 44; height: 44; radius: 14
                                        color: Qt.alpha(Theme.accent,tile.hovered ? 0.22 : 0.11)
                                        Text { anchors.centerIn: parent; font.family: Theme.font; font.pixelSize: 23; color: Theme.accent; text: win.icons[tile.modelData] }
                                    }
                                    Column {
                                        x: 66; width: parent.width-100; anchors.verticalCenter: parent.verticalCenter; spacing: 4
                                        SettingsLabel { text: win.names[tile.modelData]; font.weight: Font.DemiBold }
                                        SettingsLabel { text: win.hints[tile.modelData]; font.pixelSize: 13; color: Theme.dim }
                                    }
                                    Text { anchors.verticalCenter: parent.verticalCenter; anchors.right: parent.right; anchors.rightMargin: 14; text: "›"; font.pixelSize: 25; color: Theme.dim }
                                }
                            }
                        }
                        SettingsLabel { visible: !win.sections.some(i=>win.matches(i)); text: "Ничего не найдено. Попробуй другой запрос."; color: Theme.dim }
                    }
                    AppImageSettings { visible: win.visible && win.page===10; width: parent.width }
                    ThemeSettings { visible: win.page===9; width: parent.width }
                    Column {
                        id: about
                        visible: win.page===8
                        width: parent.width
                        spacing: 12
                        readonly property var info: win.page===8 ? win.settingsData : ({})
                        readonly property bool busy: worker.running && worker.section===8
                        SettingsSection {
                            heading: "TetoOS"
                            glyph: "󰣇"
                            detail: about.info.version ? (about.info.partial ? "Параметры · " : "Сборка · ")+about.info.version : ""
                            SettingsLabel {
                                text: about.busy ? (worker.installing ? "Установка обновления…" : "Получение данных…") : about.info.error || about.info.status || "Проверка обновлений TetoOS на GitHub"
                                color: about.info.error ? Theme.red : Theme.fg
                                font.weight: Font.DemiBold
                            }
                            SettingsLabel {
                                visible: !!about.info.latest && !about.busy
                                text: "На GitHub · "+(about.info.latest || "")+"   —   "+(about.info.title || "")
                                color: Theme.dim
                                font.pixelSize: 14
                            }
                            SettingsLabel {
                                visible: !!about.info.checked && !about.busy
                                text: "Проверено "+(about.info.checked || "")
                                color: Theme.dim
                                font.pixelSize: 13
                            }
                            SettingsLabel {
                                visible: !!about.info.backup && !about.busy
                                text: "Резервная копия · "+(about.info.backup || "")
                                color: Theme.dim
                                font.pixelSize: 13
                            }
                            SettingsLabel {
                                visible: !!about.info.target && !about.busy
                                text: "Перед установкой будет создана резервная копия. Параметры могут закрыться при перезагрузке панели."
                                color: Theme.dim
                                font.pixelSize: 14
                            }
                            SettingsLabel {
                                visible: !!about.info.target && !about.busy
                                text: (about.info.files || []).join("\n")
                                wrapMode: Text.WrapAnywhere
                                font.pixelSize: 13
                            }
                            Flow {
                                width: parent.width; spacing: 8
                                SettingsAction {
                                    objectName: "installTetoUpdate"
                                    visible: !!about.info.target && !about.busy
                                    enabled: !worker.running
                                    width: 242; selected: true
                                    text: "Установить обновление"
                                    onClicked: win.request(["install",about.info.target])
                                }
                                SettingsAction {
                                    width: 235; selected: !about.info.target
                                    enabled: !worker.running
                                    text: "Проверить обновления"
                                    onClicked: win.request(["check"])
                                }
                                SettingsAction {
                                    width: 206
                                    text: "Изменения на GitHub ↗"
                                    onClicked: Qt.openUrlExternally("https://github.com/KOTIKMYAU/TetoOS/commits/main/")
                                }
                            }
                        }
                        SettingsSection {
                            heading: "Характеристики"
                            glyph: "󰍹"
                            Repeater {
                                model: about.info.rows || []
                                Row {
                                    required property var modelData
                                    width: parent.width; spacing: 12
                                    SettingsLabel { id: specName; width: Math.min(196, parent.width*0.36); text: parent.modelData[0]; color: Theme.dim }
                                    SettingsLabel { width: parent.width-specName.width-parent.spacing; text: parent.modelData[1]; horizontalAlignment: Text.AlignRight }
                                }
                            }
                        }
                    }
                    Column {
                        visible: win.page===0; width: parent.width; spacing: 9
                        SettingsSection {
                            heading: "Сетевые интерфейсы"; glyph: "󰈀"
                            Repeater {
                                model: win.settingsData.devices || []
                                SettingsLabel { required property var modelData; text: modelData[0]+"   ·   "+modelData[2]+"   "+modelData[3]; color: Theme.dim }
                            }
                            SettingsAction {
                                text: "Настроить подключения, IP и DNS  ↗"
                                enabled: true
                                onClicked: { win.close(); Quickshell.execDetached(["python3", Quickshell.shellDir+"/scripts/default_apps.py", "launch", "network"]) }
                            }
                        }
                        SettingsSection {
                            heading: "Беспроводная сеть"; glyph: "󰤨"
                            SettingsToggle { text: "Wi-Fi"; visible: win.settingsData.wifi!==undefined; enabled: !worker.running
                            checked: !!win.settingsData.wifi
                            onClicked: win.request(["radio","wifi",checked?"on":"off"])
                        }
                            Column {
                                width: parent.width; spacing: 7; visible: win.ssid!==""
                                SettingsLabel { text: "Подключение к "+win.ssid }
                                TextField { id: password; width: parent.width; echoMode: TextInput.Password; placeholderText: "Пароль или оставь пустым для сохранённой сети"; onAccepted: win.request(["join",win.ssid]) }
                                SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  text: "Подключиться"; onClicked: win.request(["join",win.ssid]) }
                            }
                            Repeater {
                                model: win.page===0 ? win.settingsData.rows || [] : []
                                SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  required property var modelData
                                    selected: modelData[3]
                                    text: (selected?"✓  ":"")+modelData[0]+"    "+modelData[1]+"%    "+modelData[2]
                                    onClicked: { win.ssid=modelData[0]; password.clear(); scroll.contentY=0; password.forceActiveFocus() }
                                }
                            }
                        }

                        SettingsSection {
                            heading: "Сохранённые подключения"; glyph: "󰆓"; visible: !!win.settingsData.profiles?.length
                            Repeater {
                                model: win.settingsData.profiles || []
                                SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  required property string modelData; text: "Подключить   ·   "+modelData; onClicked: win.request(["connection","up","id",modelData]) }
                            }
                        }
                    }
                    Column {
                        visible: win.page===1; width: parent.width; spacing: 9
                        SettingsSection {
                            heading: "Адаптер"; glyph: "󰂯"
                            SettingsLabel { visible: !worker.running && win.settingsData.on===undefined; text: "Bluetooth недоступен. Проверь адаптер и службу Bluetooth." }
                            SettingsToggle { text: "Bluetooth"; visible: win.settingsData.on!==undefined; enabled: !worker.running
                            checked: !!win.settingsData.on
                            onClicked: win.request(["power",checked?"on":"off"])
                        }
                        }
                        SettingsSection {
                            heading: "Устройства"; glyph: "󰌌"; visible: !!win.settingsData.on
                            SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  visible: !!win.settingsData.on; text: "Найти устройства"; onClicked: win.request(["scan"]) }
                        SettingsLabel { visible: !worker.running && !(win.settingsData.rows || []).length; text: "Устройств пока нет. Включи режим сопряжения и запусти поиск."; color: Theme.dim }
                            Repeater {
                                model: win.page===1 ? win.settingsData.rows || [] : []
                                SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  required property var modelData; text: (modelData[2]?"Отключить":"Подключить")+"   ·   "+modelData[1]; onClicked: win.request([modelData[2]?"disconnect":"connect",modelData[0]]) }
                            }
                        }
                    }
                    Column {
                        visible: win.page===2; width: parent.width; spacing: 9

                        SettingsSection {
                            heading: "Громкость звука"; glyph: "󰕾"; detail: volume.value.toFixed(0)+"%"
                            SettingsSlider { id: volume; value: win.host.volume; onPressedChanged: if (!pressed) win.host.setVolume(value) }
                            SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  text: win.host.muted?"Включить звук":"Выключить звук"; onClicked: win.host.volumeMute() }
                        }

                        SettingsSection {
                            heading: "Микрофон"; glyph: "󰍬"; detail: mic.value.toFixed(0)+"%"
                            SettingsSlider { id: mic; value: win.settingsData.level || 0; onPressedChanged: if (!pressed) win.request(["set-volume","@DEFAULT_AUDIO_SOURCE@",Math.round(value)+"%"]) }
                            SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  text: win.settingsData.mute?"Включить микрофон":"Выключить микрофон"; onClicked: win.request(["set-mute","@DEFAULT_AUDIO_SOURCE@","toggle"]) }
                        }
                        SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  text: "Открыть микшер PulseAudio ↗"; onClicked: { win.close(); Quickshell.execDetached(["pavucontrol"]) } }
                    }
                    Column {
                        visible: win.page===3; width: parent.width; spacing: 10
                        SettingsSection {
                            heading: "Мониторы и яркость"; glyph: "󰃠"; detail: light.value.toFixed(0)+"%"
                            Repeater { model: win.page===3 ? win.settingsData.rows || [] : []; SettingsLabel { required property string modelData; text: modelData } }

                            SettingsSlider { id: light; from: 5; value: win.host.brightness; onPressedChanged: if (!pressed) win.host.setBrightness(value) }
                        }
                        SettingsSection {
                            heading: "Рабочий стол и блокировка"; glyph: "󰸉"
                            Image {
                            width: parent.width; height: 148
                            id: wallpaperPreview
                            source: win.page===3 && win.visible && Theme.wallpaperPath ? "file://"+Theme.wallpaperPath : ""
                            visible: wallpaperPreview.status===Image.Ready
                            sourceSize.width: 900; asynchronous: true; cache: false
                            fillMode: Image.PreserveAspectCrop; clip: true
                        }
                        SettingsAction {
                                text: "Выбрать обои    ›"
                                selected: true
                                onClicked: win.wallpaperRequested()
                            }
                            SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  text: "Заблокировать экран"; onClicked: win.host.sessionLock() }
                        }
                    }
                    Column {
                        visible: win.page===4; width: parent.width; spacing: 8
                        enabled: !mouseWorker.running && win.cursorThemes.length>0
                        SettingsLabel {
                            visible: mouseWorker.running || !!win.mouseError || !win.cursorThemes.length
                            text: mouseWorker.running ? "Загрузка параметров…" : win.mouseError || "Нажми «Обновить», чтобы загрузить настройки."
                        }

                        SettingsSection {
                            heading: "Тема курсора"; glyph: "󰇀"; detail: "Всего: "+win.cursorThemes.length
                            GridView {
                                id: themeBox
                                width: parent.width
                                height: Math.max(84,Math.min(252,Math.ceil(count/Math.max(1,Math.round((width-12)/cellWidth)))*cellHeight,scroll.height-430))
                                clip: true
                                model: win.cursorThemes
                                cellWidth: (width-12)/Math.max(1,Math.floor((width-12)/245))
                                cellHeight: 84
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                                delegate: ItemDelegate {
                                    id: tileCursor
                                    required property int index
                                    required property string modelData
                                    width: themeBox.cellWidth-8; height: 76
                                    highlighted: themeBox.currentIndex===index
                                    onClicked: themeBox.currentIndex=index
                                    background: Rectangle {
                                        radius: 12
                                        color: tileCursor.highlighted ? Theme.selected : tileCursor.hovered ? Theme.hover : Theme.raised
                                        border.color: tileCursor.highlighted || tileCursor.visualFocus ? Theme.accent : Theme.border
                                    }
                                    contentItem: Item {
                                        Rectangle {
                                            width: 56; height: 56; radius: 9
                                            anchors.verticalCenter: parent.verticalCenter
                                            color: "#928c95"
                                            Image {
                                                id: pointerIcon
                                                anchors.centerIn: parent
                                                width: 46; height: 46
                                                fillMode: Image.PreserveAspectFit
                                                source: win.previews[tileCursor.index] || ""
                                                scale: tileCursor.hovered ? 1.15 : 1
                                                Behavior on scale { NumberAnimation { duration: 120 } }
                                            }
                                            Text { anchors.centerIn: parent; visible: pointerIcon.status!==Image.Ready; text: "—"; color: "white" }
                                        }
                                        Text {
                                            x: 68; width: parent.width-72; anchors.verticalCenter: parent.verticalCenter
                                            text: tileCursor.modelData; textFormat: Text.PlainText
                                            color: tileCursor.highlighted ? Theme.accent : Theme.fg
                                            font.pixelSize: 14; font.bold: tileCursor.highlighted
                                            wrapMode: Text.Wrap; maximumLineCount: 3; elide: Text.ElideRight
                                        }
                                    }
                                }
                            }
                        }
                        SettingsSection {
                            heading: "Кнопки, движение и прокрутка"; glyph: "󰍽"
                            Row {
                                id: buttons
                                property bool rightPrimary: false
                                width: parent.width; spacing: 8
                                SettingsLabel {
                                    text: "Основная кнопка мыши"
                                    width: parent.width*0.52; height: 42
                                    verticalAlignment: Text.AlignVCenter
                                }
                                SettingsAction {
                                    width: (parent.width*0.48-16)/2
                                    text: "Левая"; selected: !buttons.rightPrimary
                                    onClicked: buttons.rightPrimary=false
                                }
                                SettingsAction {
                                    width: (parent.width*0.48-16)/2
                                    text: "Правая"; selected: buttons.rightPrimary
                                    onClicked: buttons.rightPrimary=true
                                }
                            }
                            Row {
                                width: parent.width; spacing: 20
                                Column {
                                    width: (parent.width-20)/2
                                    SettingsLabel { text: "Размер курсора   "+size.value.toFixed(0)+" px" }
                                    SettingsSlider { id: size; from: 8; to: 128 }
                                }
                                Column {
                                    width: (parent.width-20)/2
                                    SettingsLabel { text: "Чувствительность   "+speed.value.toFixed(2) }
                                    SettingsSlider { id: speed; from: -1; to: 1; stepSize: 0.01 }
                                }
                            }
                            SettingsToggle { id: accel; text: "Ускорение указателя" }
                            SettingsToggle { id: natural; text: "Естественная прокрутка" }
                            SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  text: "Применить"; selected: true; onClicked: win.request([win.cursorThemes[themeBox.currentIndex],String(size.value),speed.value.toFixed(2),accel.checked?"adaptive":"flat",String(natural.checked),String(buttons.rightPrimary)]) }
                        }
                    }
                    Column {
                        id: appList
                        property string expanded: ""
                        function choose(role, desktopId) {
                            win.request([role, desktopId])
                            expanded = ""
                        }
                        readonly property var symbols: ({terminal:"",browser:"",files:"",editor:"",mail:"",pdf:"",images:"",video:"",audio:""})
                        visible: win.page===6
                        width: parent.width
                        spacing: 8
                        Repeater {
                            model: win.page===6 ? win.settingsData.rows || [] : []
                            Column {
                                id: category
                                required property var modelData
                                readonly property bool opened: appList.expanded===modelData.key
                                width: parent.width
                                spacing: 4
                                Button {
                                    id: roleButton
                                    width: parent.width
                                    height: 62
                                    enabled: !worker.running && category.modelData.apps.length>0
                                    onClicked: appList.expanded=category.opened ? "" : category.modelData.key
                                    background: Rectangle {
                                        radius: 11
                                        color: roleButton.hovered ? Theme.hover : Theme.raised
                                        border.color: category.opened || roleButton.visualFocus ? Theme.accent : Qt.alpha(Theme.fg,0.07)
                                    }
                                    contentItem: Item {
                                        Text {
                                            x: 12; anchors.verticalCenter: parent.verticalCenter
                                            font.family: Theme.font; font.pixelSize: 21; color: Theme.accent
                                            text: appList.symbols[category.modelData.key]
                                        }
                                        Text {
                                            x: 52; width: parent.width*0.49-52; anchors.verticalCenter: parent.verticalCenter
                                            text: category.modelData.title; color: Theme.fg
                                            font.pixelSize: 15; font.weight: Font.DemiBold; elide: Text.ElideRight
                                        }
                                        Text {
                                            anchors.right: parent.right; anchors.rightMargin: 40
                                            width: parent.width*0.5-40; anchors.verticalCenter: parent.verticalCenter
                                            text: category.modelData.name || (category.modelData.apps.length ? "Выбрать" : "Нет подходящих программ")
                                            textFormat: Text.PlainText; color: category.opened ? Theme.accent : Theme.dim
                                            font.pixelSize: 14; horizontalAlignment: Text.AlignRight; elide: Text.ElideRight
                                        }
                                        Text {
                                            anchors.right: parent.right; anchors.rightMargin: 12; anchors.verticalCenter: parent.verticalCenter
                                            text: category.opened ? "⌃" : "⌄"; color: Theme.accent
                                            visible: roleButton.enabled; font.pixelSize: 18
                                        }
                                    }
                                }
                                Repeater {
                                    model: category.opened ? category.modelData.apps : []
                                    SettingsAction {
                                        required property var modelData
                                        selected: category.modelData.active===modelData.id
                                        text: (selected ? "✓   " : "     ")+modelData.name
                                        enabled: !worker.running
                                        onClicked: appList.choose(category.modelData.key, modelData.id)
                                    }
                                }
                            }
                        }
                    }
                    Column {
                        visible: win.page===5; width: parent.width; spacing: 10
                        SettingsSection {
                            heading: "Режим уведомлений"; glyph: "󰂚"
                            SettingsToggle { text: "Не беспокоить"; checked: win.host.dnd; onClicked: win.host.dndToggle() }
                        SettingsLabel { text: win.host.dnd ? "Всплывающие уведомления отключены." : "Новые уведомления появляются на рабочем столе."; color: Theme.dim; font.pixelSize: 14 }
                        }
                        SettingsSection {
                            heading: "Активные уведомления"; glyph: "󰎟"
                            SettingsAction { enabled: win.page===4 ? !mouseWorker.running : !worker.running;  text: "Скрыть все всплывающие уведомления"; onClicked: win.host.notificationClearActive() }
                        }
                    }
                }
            }
        }
    }
}
