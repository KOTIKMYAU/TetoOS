from pathlib import Path
from time import sleep


def watch_caps_lock(led_directory):
    previous_state = None
    while True:
        states = []
        for brightness in led_directory.glob("*::capslock/brightness"):
            try:
                states.append(brightness.read_text().strip() == "1")
            except OSError:
                continue

        if states:
            state = any(states)
            if state != previous_state:
                print(int(state), flush=True)
                previous_state = state

        sleep(0.1)


if __name__ == "__main__":
    watch_caps_lock(Path("/sys/class/leds"))
