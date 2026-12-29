"""Local system details and an on-demand, read-only TetoOS update check."""
import json
import platform
import re
import shutil
import sys
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path

API = "https://api.github.com/repos/KOTIKMYAU/TetoOS/commits/main"
STATE = Path.home() / ".local/state/tetoos"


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


def check(local, partial=False):
    request = urllib.request.Request(API, headers={"User-Agent": "TetoOS-Settings",
                                                  "Cache-Control": "no-cache"})
    try:
        with urllib.request.urlopen(request, timeout=8) as response:
            result = json.load(response)
        latest = result["sha"]
        if not re.fullmatch("[0-9a-f]{40}", latest):
            raise ValueError()
        title = result["commit"]["message"].splitlines()[0][:150]
    except urllib.error.HTTPError as error:
        if error.code in (403, 429):
            return {"error": "GitHub временно ограничил запросы. Попробуй позже."}
        return {"error": f"GitHub вернул ошибку {error.code}. Попробуй позже."}
    except OSError:
        return {"error": "Нет связи с GitHub. Проверь подключение и повтори попытку."}
    except (ValueError, KeyError, TypeError, IndexError):
        return {"error": "Не удалось прочитать ответ GitHub."}
    if not local:
        status = "Версия установки неизвестна"
    elif partial:
        status = ("Параметры из последней сборки" if latest == local else
                  "На GitHub другая сборка TetoOS")
    else:
        status = ("Установлена последняя версия" if latest == local else
                  "Доступно обновление TetoOS")
    return {"status": status, "latest": latest[:8], "title": title,
            "checked": datetime.now().strftime("%d.%m.%Y в %H:%M")}


if __name__ == "__main__":
    installed = revision("revision")
    local = installed or revision("settings-revision")
    partial = bool(local and not installed)
    data = {"rows": details(), "version": local[:8] or "Не определена", "partial": partial}
    if sys.argv[1:] == ["check"]:
        data.update(check(local, partial))
    print(json.dumps({"data": data}))
