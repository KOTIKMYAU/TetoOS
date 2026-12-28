"""Desktop associations and launchers for TetoOS."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

from gi.repository import Gio, GioUnix

CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
TERMINALS = CONFIG / "xdg-terminals.list"
# First MIME type determines the selection displayed in the panel.
ROLES = {
    "terminal": ("Терминал", "TerminalEmulator", ()),
    "browser": ("Браузер", "WebBrowser", ("x-scheme-handler/https", "x-scheme-handler/http", "text/html", "application/xhtml+xml")),
    "files": ("Файловый менеджер", "FileManager", ("inode/directory",)),
    "editor": ("Текстовый редактор", "TextEditor", ("text/plain",)),
    "mail": ("Почта", "Email", ("x-scheme-handler/mailto",)),
    "pdf": ("Документы PDF", "", ("application/pdf",)),
    "images": ("Изображения", "", ("image/png", "image/jpeg", "image/webp", "image/gif", "image/bmp")),
    "video": ("Видео", "", ("video/mp4", "video/webm", "video/x-matroska", "video/x-msvideo")),
    "audio": ("Музыка", "", ("audio/mpeg", "audio/flac", "audio/ogg", "audio/x-wav")),
}


def preferred(role):
    if role == "terminal":
        if TERMINALS.is_file():
            for line in TERMINALS.read_text().splitlines():
                entry = line.strip().split(":", 1)[0]
                if entry.endswith(".desktop") and "/" not in entry:
                    app = GioUnix.DesktopAppInfo.new(entry)
                    if app and "TerminalEmulator" in (app.get_categories() or "").split(";"):
                        return app
        return GioUnix.DesktopAppInfo.new("kitty.desktop")
    return Gio.AppInfo.get_default_for_type(ROLES[role][2][0], False)


def choices(role, installed):
    title, category, types = ROLES[role]
    current = preferred(role)
    options = {}
    for app in installed:
        categories = (app.get_categories() or "").split(";")
        supported = app.get_supported_types() or ()
        if (category and category in categories) or (types and types[0] in supported):
            options[app.get_id()] = app
    if current and current.get_id():
        options[current.get_id()] = current
    return current, options


def set_default(role, app):
    if role == "terminal":
        CONFIG.mkdir(parents=True, exist_ok=True)
        lines = TERMINALS.read_text().splitlines() if TERMINALS.exists() else []
        lines = [app.get_id()] + [line for line in lines if line.strip() != app.get_id()]
        with tempfile.NamedTemporaryFile(mode="w", dir=CONFIG, delete=False) as out:
            out.write("\n".join(lines) + "\n")
        os.replace(out.name, TERMINALS)
    else:
        for i, mime in enumerate(ROLES[role][2]):
            if i == 0 or role == "browser" or mime in (app.get_supported_types() or ()):
                if not app.set_as_default_for_type(mime):
                    raise RuntimeError("Не удалось сохранить выбор для " + mime)


def panel(args):
    installed = [a for a in Gio.AppInfo.get_all() if a.get_id() and a.should_show()]
    message = ""
    if args:
        role, desktop_id = args
        _, options = choices(role, installed)
        if desktop_id not in options:
            raise ValueError("Приложение недоступно. Нажми «Обновить».")
        set_default(role, options[desktop_id])
        message = ROLES[role][0] + " — " + options[desktop_id].get_display_name()
    rows = []
    for role, (title, _, _) in ROLES.items():
        current, options = choices(role, installed)
        rows.append(dict(key=role, title=title, active=current.get_id() if current else "",
                         name=current.get_display_name() if current else "",
                         apps=[dict(id=a.get_id(), name=a.get_display_name())
                               for a in sorted(options.values(), key=lambda a: a.get_display_name().casefold())]))
    return dict(data=dict(rows=rows), msg=message)


def launch(role):
    app = preferred("terminal" if role == "network" else role)
    if not app:
        fallback = {"terminal": ["kitty"], "browser": ["firefox"], "editor": ["kitty", "nano"],
                    "network": ["kitty", "nmtui", "edit"], "files": ["xdg-open", str(Path.home())]}
        os.execvp(fallback[role][0], fallback[role])
    if role == "network":
        command = [s for s in shlex.split(app.get_commandline()) if not s.startswith("%")]
        command += [app.get_string("X-TerminalArgExec") or "-e", "nmtui", "edit"]
        os.execvp(command[0], command)
    files = [Gio.File.new_for_path(str(Path.home()))] if role == "files" else []
    app.launch(files, None)


if __name__ == "__main__":
    if sys.argv[1:2] == ["launch"]:
        try:
            launch(sys.argv[2])
        except Exception as error:
            subprocess.run(["notify-send", "--", "Не удалось открыть приложение", str(error)])
    else:
        try:
            print(json.dumps(panel(sys.argv[1:])))
        except Exception as error:
            print(json.dumps(dict(error=str(error)[:250])))
