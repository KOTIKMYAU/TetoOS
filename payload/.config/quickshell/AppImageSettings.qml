import "."
import QtQuick
import QtQuick.Controls
import QtCore
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Io

Column {
    id: page
    spacing: 12
    property bool browsing: true
    property var installed: []
    property string message: ""
    property string pending: ""
    property bool failed: false
    function request(args) {
        if (worker.running) return
        pending = ""
        failed = false
        message = args[0] === "add" ? "Копирование приложения…" : ""
        worker.command = ["/usr/bin/python3",Quickshell.shellDir+"/scripts/appimages.py"].concat(args)
        worker.running = true
    }
    function select(path) {
        if (file.text !== path) file.text = path
        title.text = path.split("/").pop().replace(/\.appimage$/i,"").replace(/[-_](x86_64|amd64|x64|aarch64)$/i,"").replace(/_/g," ").slice(0,100)
        browsing = false
        message = ""
    }
    Component.onCompleted: if (visible) request(["list"])
    onVisibleChanged: {
        pending = ""
        if (visible) request(["list"])
    }
    Process {
        id: worker
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const result = JSON.parse(text)
                    page.failed = !!result.error
                    page.message = result.error || result.message || ""
                    if (result.rows) page.installed = result.rows
                    if (result.rows && worker.command[2] === "add") {
                        file.clear()
                        title.clear()
                    }
                } catch (e) {
                    page.failed = true
                    page.message = "Не удалось обработать файл."
                }
            }
        }
    }
    FolderListModel {
        id: files
        folder: StandardPaths.writableLocation(StandardPaths.DownloadLocation)
        nameFilters: ["*.AppImage"]
        caseSensitive: false
        showDirsFirst: false
        sortField: FolderListModel.Name
    }
    component Field: TextField {
        height: 42; leftPadding: 12; selectByMouse: true
        color: Theme.fg; placeholderTextColor: Theme.dim
        background: Rectangle {
            radius: 8; color: Theme.field
            border.color: parent.activeFocus ? Theme.accent : Theme.border
        }
    }
    SettingsSection {
        heading: "Добавить в поиск"; glyph: "󰐕"
        detail: "AppImage"
        enabled: !worker.running
        Row {
            spacing: 8; width: parent.width
            Field {
                id: file; width: parent.width-145
                placeholderText: "Путь к файлу .AppImage"
                onTextEdited: page.select(text)
            }
            SettingsAction { width: 137; text: page.browsing ? "Скрыть список" : "Выбрать файл"; onClicked: page.browsing = !page.browsing }
        }
        Column {
            width: parent.width; spacing: 6; visible: page.browsing
            Row {
                width: parent.width; spacing: 6
                SettingsAction { width: 46; text: "↑"; enabled: !!files.parentFolder.toString(); onClicked: files.folder = files.parentFolder }
                SettingsAction { width: 115; text: "Загрузки"; onClicked: files.folder = StandardPaths.writableLocation(StandardPaths.DownloadLocation) }
                SettingsAction { width: 135; text: "Домашняя"; onClicked: files.folder = StandardPaths.writableLocation(StandardPaths.HomeLocation) }
            }
            SettingsLabel { text: decodeURIComponent(files.folder.toString().replace(/^file:\/\//,"")); color: Theme.dim; elide: Text.ElideLeft; maximumLineCount: 1; textFormat: Text.PlainText }
            ListView {
                width: parent.width; height: Math.min(174,contentHeight)
                clip: true; model: files; spacing: 3
                boundsBehavior: Flickable.StopAtBounds
                onCountChanged: positionViewAtBeginning()
                ScrollBar.vertical: ScrollBar {}
                delegate: SettingsAction {
                    required property string fileName
                    required property bool fileIsDir
                    required property url fileUrl
                    required property string filePath
                    width: ListView.view.width-12; height: 39
                    text: (fileIsDir ? "▸   " : "＋   ") + fileName
                    selected: !fileIsDir
                    onClicked: {
                        if (fileIsDir) files.folder = fileUrl
                        else page.select(filePath)
                    }
                }
            }
            SettingsLabel { visible: files.count === 0; color: Theme.dim; text: "Здесь нет файлов AppImage." }
        }
        Row {
            spacing: 8; width: parent.width
            Field { id: title; width: parent.width-145; maximumLength: 100; placeholderText: "Название в поиске" }
            SettingsAction {
                width: 137; text: "Добавить"; selected: true
                enabled: !!title.text.trim() && !!file.text.trim()
                onClicked: page.request(["add",file.text,title.text])
            }
        }
        SettingsLabel { color: Theme.dim; text: "Добавляй только доверенные файлы. TetoOS сохранит отдельную копию и создаст ярлык без запуска приложения." }
    }
    SettingsLabel { visible: !!text; text: page.message; color: page.failed ? Theme.red : Theme.accent }
    SettingsSection {
        heading: "Добавленные приложения"; glyph: "󰀻"; detail: String(page.installed.length)
        SettingsLabel { visible: !page.installed.length; color: Theme.dim; text: "Здесь появятся приложения, добавленные через эту панель." }
        Repeater {
            model: page.installed
            Row {
                id: row
                required property var modelData
                width: parent.width; spacing: 8
                readonly property bool confirming: page.pending === modelData.key
                SettingsLabel {
                    width: parent.width-174; height: 42; verticalAlignment: Text.AlignVCenter
                    maximumLineCount: 1; elide: Text.ElideRight; text: row.modelData.name
                }
                SettingsAction {
                    width: 166; enabled: !worker.running
                    text: row.confirming ? "Подтвердить" : "Удалить"
                    onClicked: {
                        if (row.confirming) page.request(["remove",row.modelData.key])
                        else page.pending = row.modelData.key
                    }
                }
            }
        }
        SettingsAction { visible: !!page.pending; text: "Отмена удаления ярлыка и копии"; onClicked: page.pending = "" }
    }
}
