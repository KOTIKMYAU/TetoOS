"""Local system details and on-demand TetoOS updates."""
import json
import platform
import re
import shutil
import sys
import subprocess
from datetime import datetime
from pathlib import Path

from teto_update import STATE, UpdateError, update


def read(path):
    try:
        return Path(path).read_text(errors="replace").strip()
    except OSError:
        return ""


def revision(name):
    value = read(STATE / name)
    return value if re.fullmatch("[0-9a-f]{40}", value) else ""


def details():
    cpu = re.search(r"^model name\s*:\s*(.+)", read("/proc/cpuinfo"), re.M)
    mem = re.search(r"MemTotal:\s*(\d+)", read("/proc/meminfo"))
    disk = shutil.disk_usage(Path.home())
    gib = 1024 ** 3
    return [
        ["Устройство", read("/sys/class/dmi/id/product_name") or platform.node()],
        ["Система", platform.freedesktop_os_release().get("PRETTY_NAME", "Linux")],
        ["Ядро", platform.release() + " · " + platform.machine()],
        ["Процессор", cpu[1] if cpu else platform.processor()],
        ["Оперативная память", f"{int(mem[1]) / 1024**2:.1f} ГиБ" if mem else "Нет данных"],
        ["Домашний раздел", f"Свободно {disk.free/gib:.1f} из {disk.total/gib:.1f} ГиБ"],
    ]


def main(args):
    marker = "revision" if revision("revision") else "settings-revision"
    data = {"rows": details()}
    if args == ["check"] or (len(args) == 2 and args[0] == "install"):
        try:
            data.update(update(marker, args[1] if len(args) == 2 else None))
            data["checked"] = datetime.now().strftime("%d.%m.%Y в %H:%M")
        except UpdateError as error:
            data["error"] = str(error)
        except (subprocess.SubprocessError, OSError, ValueError):
            data["error"] = "Не удалось обновить TetoOS. Проверь доступ к GitHub и свободное место."
    local = revision(marker)
    if not args and local:
        last = read(STATE / "last-update").splitlines()
        if len(last)==2 and last[0]==local and Path(last[1]).is_dir():
            data["backup"] = last[1]
    data.update(version=local[:8] or "Не определена", partial=bool(local and marker=="settings-revision"))
    return data


if __name__ == "__main__":
    print(json.dumps({"data": main(sys.argv[1:])}))
