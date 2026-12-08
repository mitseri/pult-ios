"""Кэш «сначала прошлый ответ»: страница получает его сразу, свежий считается в фоне и переживает перезапуск."""
import json
import os
import threading
import time
from pathlib import Path

DIR = Path(__file__).resolve().parent / "cache"
log = print


class Cached:
    def __init__(self, name, build, ttl):
        self.name, self.build, self.ttl = name, build, ttl
        self.file = DIR / (name + ".json")
        self.lock = threading.Lock()
        self.data, self.at, self.tried = None, 0.0, 0.0
        try:
            saved = json.loads(self.file.read_text(encoding="utf-8"))
            self.data, self.at = saved["d"], float(saved["at"])
        except (OSError, ValueError, KeyError, TypeError):
            pass

    def get(self):
        """(данные, устарели ли). Ждёт только когда показать ещё нечего."""
        if self.data is None:
            with self.lock:
                if self.data is None:
                    self._update()
            return self.data, False
        stale = time.time() - self.at > self.ttl
        if stale and time.time() - self.tried > 20 and self.lock.acquire(blocking=False):
            self.tried = time.time()
            threading.Thread(target=self._background, daemon=True).start()
        return self.data, stale

    def warm(self):
        threading.Thread(target=self._quiet, args=(self.get,), daemon=True).start()

    def _update(self):
        data = self.build()
        self.data, self.at = data, time.time()
        try:
            DIR.mkdir(exist_ok=True)
            tmp = self.file.with_suffix(".tmp")
            tmp.write_text(json.dumps({"at": self.at, "d": data}, ensure_ascii=False), encoding="utf-8")
            os.replace(tmp, self.file)
        except OSError as e:
            log(f"кэш {self.name}: {e}")

    def _quiet(self, fn):
        try:
            fn()
        except Exception as e:          # фоновое обновление: прошлый ответ остаётся
            log(f"кэш {self.name}: {type(e).__name__}: {e}"[:300])

    def _background(self):
        try:
            self._quiet(self._update)
        finally:
            self.lock.release()
