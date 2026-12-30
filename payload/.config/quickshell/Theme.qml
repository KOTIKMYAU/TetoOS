pragma Singleton

import QtQuick
import QtCore as Core
import Quickshell
import Quickshell.Io

Singleton {
    id: theme

    property var palette: null
    property string wallpaperPath: ""

    readonly property color bg: shade("surface", "#1b1423")
    readonly property color card: palette ? Qt.alpha(cardSolid, 0.90) : "#e6291b32"
    readonly property color cardSolid: shade("surface_container", "#261a2f")
    readonly property color border: shade("outline_variant", "#80564a6a")
    readonly property color borderStrong: shade("primary", "#d9c477a0")
    readonly property color fg: shade("on_surface", "#fff0f8")
    readonly property color dim: shade("on_surface_variant", "#d4b8ce")
    readonly property color muted: shade("outline", "#ad91a9")
    readonly property color accent: shade("primary", "#ffa2cd")
    readonly property color red: shade("error", "#ff82a4")
    readonly property color green: shade("secondary", "#a5e6aa")
    readonly property color yellow: shade("tertiary", "#ffe298")
    readonly property color mauve: shade("secondary", "#d7afff")
    readonly property color teal: shade("tertiary", "#92e0d0")
    readonly property color sky: shade("secondary", "#bdb5ff")
    readonly property color peach: shade("tertiary", "#ffc0ad")
    readonly property color hover: shade("surface_container_highest", "#3b2945")
    readonly property color titleBar: shade("secondary_container", "#452841")
    readonly property color field: shade("surface_container_lowest", "#18111f")
    readonly property color raised: shade("surface_container_high", "#33243e")
    readonly property color selected: shade("primary_container", "#56304c")
    readonly property color bevel: shade("outline_variant", "#68506b")
    readonly property string font: "JetBrainsMono Nerd Font"
    readonly property int corner: 4

    function shade(role, fallback) {
        return palette?.[role]?.dark?.color ?? fallback
    }

    Core.Settings {
        id: preferences
        location: "file://" + Quickshell.env("HOME") + "/.local/state/quickshell/theme.ini"
        property string fixedColor: ""
        property string overrides: "{}"
    }
    readonly property string globalColor: preferences.fixedColor
    readonly property var customColors: {
        try { return JSON.parse(preferences.overrides) || {} }
        catch (error) { return {} }
    }
    readonly property string manualColor: globalColor || customColors[wallpaperPath] || ""
    function setColor(hex, localOnly) {
        if (hex && !/^#[0-9a-f]{6}$/.test(hex)) return
        const colors = Object.assign({},customColors)
        if (!hex) delete colors[wallpaperPath]
        else if (localOnly) colors[wallpaperPath] = hex
        preferences.overrides = JSON.stringify(colors)
        preferences.fixedColor = localOnly ? "" : hex
        preferences.sync()
    }
    onManualColorChanged: refreshTimer.restart()
    Timer { id: refreshTimer; interval: 60; onTriggered: theme.refreshPalette() }

    function refreshPalette() {
        if ((!manualColor && !wallpaperPath) || generator.running)
            return
        generator.sourcePath = wallpaperPath
        generator.seed = manualColor
        generator.running = true
    }

    function updateWaybar(colors) {
        const roles = {
            base: "surface_container_lowest", surface: "surface_container",
            raised: "surface_container_high", title: "secondary_container",
            selected: "primary_container", text: "on_surface", dim: "on_surface_variant",
            muted: "outline", border: "outline_variant", accent: "primary",
            secondary: "secondary", danger: "error"
        }
        const rules = []
        for (const [name, role] of Object.entries(roles)) {
            const color = colors[role]?.dark?.color
            if (!/^#[a-fA-F0-9]{6}$/.test(color))
                return
            rules.push("@define-color bar_" + name + " " + color + ";")
        }
        const css = rules.join("\n") + "\n"
        if (waybarColors.text() !== css)
            waybarColors.setText(css)
    }

    FileView {
        id: waybarColors
        path: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config")
            + "/waybar/wallpaper-colors.css"
        blockLoading: true
        atomicWrites: false
        printErrors: false
    }

    function updateKitty(colors) {
        const roles = {
            background: "surface", foreground: "on_surface",
            cursor: "primary", cursor_text_color: "on_primary",
            selection_background: "primary_container", selection_foreground: "on_primary_container",
            active_border_color: "primary", inactive_border_color: "outline_variant",
            bell_border_color: "error", url_color: "tertiary",
            tab_bar_background: "surface_container_lowest",
            active_tab_background: "secondary_container", active_tab_foreground: "on_secondary_container",
            inactive_tab_background: "surface_container", inactive_tab_foreground: "on_surface_variant",
            color0: "surface_container_lowest", color8: "outline",
            color4: "primary", color12: "primary_fixed",
            color5: "secondary", color13: "secondary_fixed",
            color6: "tertiary", color14: "tertiary_fixed",
            color7: "on_surface_variant", color15: "on_surface"
        }
        const palette = []
        for (const [option, role] of Object.entries(roles)) {
            const color = colors[role]?.dark?.color
            if (!/^#[a-fA-F0-9]{6}$/.test(color))
                return
            palette.push(option + " " + color)
        }
        const conf = palette.join("\n") + "\n"
        if (kittyColors.text() !== conf)
            kittyColors.setText(conf)
    }

    FileView {
        id: kittyColors
        path: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config")
            + "/kitty/kitty-wallpaper.conf"
        blockLoading: true
        printErrors: false
    }

    FileView {
        id: wallpaperState
        path: Quickshell.env("HOME") + "/.local/state/quickshell/wallpaper-state.txt"
        preload: true
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            const path = text().trim()
            if (path !== theme.wallpaperPath) {
                theme.wallpaperPath = path
                theme.refreshPalette()
            }
        }
    }

    Process {
        id: generator
        property string sourcePath
        property string seed
        command: seed ? ["matugen", "--dry-run", "--mode", "dark", "--json", "hex", "color", "hex", seed]
                      : ["matugen", "--dry-run", "--mode", "dark", "--prefer", "saturation",
                  "--fallback-color", "#ffa2cd", "--json", "hex", "image", sourcePath]
        stdout: StdioCollector {
            onStreamFinished: {
                if (generator.seed !== theme.manualColor || generator.sourcePath !== theme.wallpaperPath || text.trim() === "")
                    return
                try {
                    const colors = JSON.parse(text).colors
                    if (colors?.primary?.dark?.color) {
                        theme.palette = colors
                        theme.updateWaybar(colors)
                        theme.updateKitty(colors)
                    }
                } catch (error) {
                    console.warn("Wallpaper palette:", error)
                }
            }
        }
        onExited: {
            if (seed !== theme.manualColor || sourcePath !== theme.wallpaperPath)
                Qt.callLater(theme.refreshPalette)
        }
    }
}
