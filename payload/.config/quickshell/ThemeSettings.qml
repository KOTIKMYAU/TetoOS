import "."
import QtQuick
import QtQuick.Controls

Column {
    id: page
    spacing: 12
    property bool localOnly: !Theme.globalColor
    function applyColor(hex) {
        Theme.setColor(hex, localOnly)
        entry.clear()
    }
    SettingsSection {
        heading: "Цвет темы"
        glyph: "󰏘"
        detail: Theme.manualColor ? Theme.manualColor.toUpperCase() : "Автоматически"
        Row {
            width: parent.width; spacing: 6
            Repeater {
                model: [Theme.bg, Theme.card, Theme.selected, Theme.accent, Theme.green, Theme.yellow]
                Rectangle {
                    required property color modelData
                    width: (parent.width-30)/6; height: 44; radius: 8
                    color: modelData; border.color: Qt.alpha(Theme.fg,0.12)
                }
            }
        }
        SettingsLabel {
            color: Theme.dim
            text: Theme.globalColor ? "Один цвет для всех обоев" : Theme.manualColor ?
                "Цвет сохранён для текущих обоев" : "Цвет подбирается по обоям"
        }
        SettingsAction {
            text: "Подбирать автоматически по обоям"
            selected: !Theme.manualColor
            onClicked: { page.applyColor(""); page.localOnly = true }
        }
    }
    SettingsSection {
        heading: "Свой цвет"
        glyph: "󰴱"
        detail: "Панели, виджеты и терминал"
        SettingsToggle {
            text: "Сохранить только для этих обоев"
            checked: page.localOnly
            onToggled: {
                page.localOnly = checked
                if (Theme.manualColor) Theme.setColor(Theme.manualColor, checked)
            }
        }
        Flow {
            width: parent.width; spacing: 10
            Repeater {
                model: ["#f389af","#ff5375","#ff765c","#ffa34d","#f0cc52","#a4d653",
                        "#44c784","#35c4b8","#51bffa","#5988ff","#9770ff","#d276f2"]
                Button {
                    id: swatch
                    required property string modelData
                    width: Math.floor((parent.width-10*11)/12)
                    height: 46
                    Accessible.name: modelData
                    onClicked: page.applyColor(modelData)
                    background: Rectangle {
                        radius: 10
                        color: swatch.modelData
                        border.width: swatch.hovered || swatch.visualFocus ? 3 : 0
                        border.color: Theme.fg
                    }
                    contentItem: Text {
                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                        text: swatch.modelData === Theme.manualColor ? "✓" : ""
                        font.bold: true; font.pixelSize: 20; color: "#17131d"
                    }
                }
            }
        }
        Row {
            width: parent.width; spacing: 10
            TextField {
                id: entry
                width: parent.width-154; height: 44
                leftPadding: 45; color: Theme.fg; font.family: Theme.font
                placeholderText: "HEX  #F389AF"; placeholderTextColor: Theme.dim
                selectByMouse: true
                readonly property bool valid: /^#?[a-fA-F0-9]{6}$/.test(text.trim())
                readonly property string hex: "#" + text.trim().replace(/^#/,"").toLowerCase()
                onAccepted: if (valid) page.applyColor(hex)
                background: Rectangle {
                    radius: 10; color: Theme.field
                    border.color: entry.activeFocus ? Theme.accent : Theme.border
                    Rectangle {
                        x: 12; y: 11; width: 22; height: 22; radius: 6
                        color: entry.valid ? entry.hex : Theme.accent
                    }
                }
            }
            SettingsAction {
                width: 144; height: 44; enabled: entry.valid; selected: true
                text: "Применить"; onClicked: page.applyColor(entry.hex)
            }
        }
        SettingsLabel {
            color: Theme.dim
            text: "Выбери оттенок или введи шесть цифр HEX. Тема адаптирует яркость для тёмного фона."
            wrapMode: Text.WordWrap
        }
    }
}
