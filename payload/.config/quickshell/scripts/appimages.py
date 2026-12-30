"""Manage TetoOS AppImage launchers without running imported binaries."""
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from gi.repository import GLib

data = Path(os.environ.get("XDG_DATA_HOME") or Path.home()/".local/share")
apps = data/"applications"
store = data/"tetoos-appimages"
prefix = "tetoos-appimage-"


def entries():
    for path in sorted(apps.glob(prefix + "*.desktop")):
        key = path.stem
        if not re.fullmatch(prefix + "[0-9a-f]{24}", key):
            continue
        entry = GLib.KeyFile()
        try:
            entry.load_from_file(str(path), GLib.KeyFileFlags.NONE)
            if entry.get_boolean("Desktop Entry", "X-TetoOS-Managed"):
                yield dict(key=key, name=entry.get_string("Desktop Entry", "Name"))
        except GLib.Error:
            continue


def icon_for(source, icon):
    # Read a root-level PNG through stdout, never extract archive paths.
    try:
        from PIL import Image
    except ImportError:
        return "application-x-executable"
    try:
        with subprocess.Popen(["timeout", "6", "7z", "x", "-so", "-bd", "-y",
                               "-r-", str(source), "*.png"], stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
            raw = proc.stdout.read(2*1024*1024)
            proc.stdout.close()
        with Image.open(io.BytesIO(raw), formats=["PNG"]) as img:
            if max(img.size) <= 2048:
                img.thumbnail((256,256))
                img.save(icon, format="PNG")
                return str(icon)
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
        pass
    return "application-x-executable"


def add(filename, title):
    src = Path(filename).expanduser().absolute()
    name = title.strip()
    if not name or len(name)>100 or not name.isprintable():
        raise ValueError("Укажи название приложения до 100 символов.")
    if not src.is_file() or src.suffix.lower() != ".appimage":
        raise ValueError("Выбери существующий файл .AppImage.")
    if src.resolve().is_relative_to(store.resolve()):
        raise ValueError("Это уже установленная копия.")
    with src.open("rb") as stream:
        header = stream.read(16)
    if header[:4] != b"\x7fELF" or header[8:11] not in (b"AI\x01", b"AI\x02"):
        raise ValueError("Файл не содержит заголовок AppImage.")
    key = prefix + hashlib.sha256(os.fsencode(src)).hexdigest()[:24]
    dest = store/(key+".AppImage")
    desktop = apps/(key+".desktop")
    icon = store/(key+".png")
    apps.mkdir(parents=True, exist_ok=True)
    store.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=store) as tmp:
        binary = Path(tmp)/"copy.AppImage"
        shutil.copyfile(src, binary)
        binary.chmod(0o700)
        picture = Path(tmp)/"icon.png"
        icon_name = icon_for(binary, picture)
        entry = GLib.KeyFile()
        quoted = re.sub(r'([\\`"$])', lambda m: chr(92)+m[0], str(dest)).replace("%","%%")
        for field,value in {"Type":"Application","Name":name,"Exec":'"'+quoted+'"',
                            "Icon":str(icon) if icon_name==str(picture) else icon_name,
                            "Categories":"Utility;","Keywords":"AppImage;TetoOS;",
                            "Terminal":"false","X-TetoOS-Managed":"true"}.items():
            entry.set_string("Desktop Entry",field,value)
        with tempfile.NamedTemporaryFile(dir=apps, delete=False) as f:
            shortcut = Path(f.name)
            f.write(entry.to_data()[0].encode())
        try:
            binary.replace(dest)
            if picture.exists():
                picture.replace(icon)
            shortcut.replace(desktop)
        finally:
            shortcut.unlink(missing_ok=True)
    return "Готово. Найди приложение в поиске по названию."


def remove(key):
    if not any(row["key"] == key for row in entries()):
        raise ValueError("Ярлык уже удалён.")
    (apps/(key+".desktop")).unlink()
    for ext in (".AppImage",".png"):
        (store/(key+ext)).unlink(missing_ok=True)
    return "Ярлык и установленная копия удалены."


if __name__ == "__main__":
    try:
        action = sys.argv[1]
        message = ""
        if action == "add":
            message = add(*sys.argv[2:])
        elif action == "remove":
            message = remove(sys.argv[2])
        print(json.dumps(dict(rows=list(entries()), message=message)))
    except (OSError, ValueError, GLib.Error) as error:
        print(json.dumps(dict(error=str(error))))
