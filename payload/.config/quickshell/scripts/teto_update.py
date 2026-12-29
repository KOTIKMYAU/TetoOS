"""Incremental, user-only TetoOS updates. Never run the downloaded installer."""
import fcntl
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HOME = Path.home().resolve()
STATE = HOME / ".local/state/tetoos"
CACHE = HOME / ".cache/tetoos/main.git"
URL = "https://github.com/KOTIKMYAU/TetoOS.git"
PERSONAL = {".config/quickshell/desktop-widgets.ini", ".config/hypr/mouse-panel.conf",
            ".config/waybar/pacman-state.css", ".config/waybar/wallpaper-colors.css"}
ALLOWED = (".config/hypr/", ".config/quickshell/", ".config/kitty/", ".config/waybar/",
           ".config/systemd/user/", ".local/bin/", ".local/share/infinite-canvas/",
           ".local/share/applications/", ".local/share/icons/")


class UpdateError(Exception):
    pass


def git(*args, cwd=None):
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, check=True,
                          timeout=60, env={**os.environ, "GIT_TERMINAL_PROMPT": "0"}).stdout


def fetch():
    if not CACHE.exists():
        CACHE.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=CACHE.parent) as tmp:
            repo = Path(tmp) / "repo"
            git("clone", "--bare", "--single-branch", "--branch", "main",
                "--filter=blob:limit=1m", URL, str(repo))
            repo.rename(CACHE)
    else:
        git("fetch", "--no-tags", URL, "+refs/heads/main:refs/heads/main", cwd=CACHE)
    return git("rev-parse", "refs/heads/main", cwd=CACHE).decode().strip()


def blob(oid, rel):
    if oid == "0"*40:
        return None
    data = git("cat-file", "blob", oid, cwd=CACHE)
    if rel.suffix not in {".png", ".svg"} and "cursors" not in rel.parts:
        data = data.replace(b"@@ARCH_HOME@@", os.fsencode(HOME))
    return data


def current(rel):
    dst = HOME / rel
    if dst.parent.resolve() != dst.parent or dst.is_symlink() or (dst.exists() and not dst.is_file()):
        raise UpdateError(f"Небезопасный путь: {rel}")
    return dst.read_bytes() if dst.exists() else None


def changes(base, target):
    try:
        git("merge-base", "--is-ancestor", base, target, cwd=CACHE)
    except subprocess.CalledProcessError:
        raise UpdateError("Версии разошлись. Автоматическая установка недоступна.")
    raw = git("diff", "--no-renames", "--raw", "--no-abbrev", "-z", base, target,
              "--", "payload", "packages.txt", cwd=CACHE).split(b"\0")
    result = []
    for header, name in zip(raw[::2], raw[1::2]):
        path = name.decode()
        if path == "packages.txt" or path.startswith("payload/.local/share/infinite-canvas/plugins/"):
            raise UpdateError("Изменились зависимости или плагины. Нужна полная установка из TTY.")
        rel = Path(path).relative_to("payload")
        if ".." in rel.parts or not str(rel).startswith(ALLOWED) or str(rel) in PERSONAL:
            continue
        oldmode, mode, old, new, _ = header[1:].decode().split()
        if {oldmode, mode} - {"100644", "100755", "000000"}:
            raise UpdateError(f"Неподдерживаемый тип файла: {rel}")
        before, after = current(rel), blob(new, rel)
        executable = mode == "100755"
        if before == after and (after is None or bool((HOME/rel).stat().st_mode & 0o100) == executable):
            continue
        if before is not None and before != after and before != blob(old, rel):
            raise UpdateError(f"Есть локальные изменения в {rel}. Файлы не заменены.")
        result.append((rel, before, after, 0o755 if executable else 0o644))
    return result


def replace(rel, data, mode):
    dst = HOME / rel
    if data is None:
        dst.unlink(missing_ok=True)
        return
    dst.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dst.parent) as tmp:
        src = Path(tmp) / "file"
        src.write_bytes(data)
        src.chmod(mode)
        os.replace(src, dst)


def apply(plan, marker, target):
    backup = Path(tempfile.mkdtemp(prefix="TetoOS-backup-", dir=HOME))
    (backup / "files" / marker).parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(HOME / marker, backup / "files" / marker)
    new_files = []
    for rel, before, _, _ in plan:
        if before is None:
            new_files.append(str(rel))
        else:
            copy = backup / "files" / rel
            copy.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(HOME / rel, copy)
    (backup / "new-files.txt").write_text("".join(f"{p}\n" for p in new_files))
    done = []
    try:
        for rel, before, after, mode in plan:
            if current(rel) != before:
                raise UpdateError(f"Во время установки изменён {rel}. Повтори проверку.")
            replace(rel, after, mode)
            done.append((rel, before))
        replace(marker, (target+"\n").encode(), 0o600)
    except BaseException:
        for rel, before in reversed(done):
            old = backup / "files" / rel
            replace(rel, before, old.stat().st_mode & 0o777 if before is not None else 0)
        raise
    return backup


def update(marker, expected=None):
    STATE.mkdir(parents=True, exist_ok=True)
    with (STATE / "update.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise UpdateError("Уже выполняется проверка или установка.")
        base = (STATE / marker).read_text().strip() if (STATE / marker).exists() else ""
        target = fetch()
        if expected is not None and expected != target:
            raise UpdateError("Ветка main изменилась. Проверь обновления ещё раз.")
        title = git("show", "-s", "--format=%s", target, cwd=CACHE).decode().strip()[:150]
        info = {"latest": target[:8], "title": title}
        if not re.fullmatch("[0-9a-f]{40}", base):
            return dict(info, status="Версия установки неизвестна. Сравнение недоступно.")
        if target == base:
            return dict(info, status="Обновлений нет")
        plan = changes(base, target)
        if not plan:
            return dict(info, status="Файлы рабочего стола уже актуальны")
        if expected is None:
            return dict(info, status="Доступно обновление TetoOS", target=target,
                        files=[str(rel) + (" (удаление)" if data is None else "")
                               for rel, _, data, _ in plan])
        rel = (STATE / marker).relative_to(HOME)
        backup = apply(plan, rel, target)
        try:
            (STATE / "last-update").write_text(target + "\n" + str(backup))
        except OSError:
            pass
        return dict(info, status="Обновление установлено. Для применения всех изменений войди в сеанс заново.",
                    backup=str(backup))
