# canvaszoom: built against the installed Hyprland headers (rebuild after every Hyprland update)
CXX ?= g++
OUT ?= canvaszoom.so
PKGS = pixman-1 libdrm hyprland libinput libudev wayland-server xkbcommon
CXXFLAGS = -shared -fPIC -fno-gnu-unique -O2 -g -std=c++2b -Wno-narrowing `pkg-config --cflags $(PKGS)`
DEST ?= $(HOME)/.local/share/infinite-canvas/lib

all: $(OUT)

$(OUT): main.cpp windowbar.hpp
	$(CXX) $(CXXFLAGS) main.cpp -o $(OUT)

# mv swaps the file atomically, so a library Hyprland has mapped is never overwritten
install: $(OUT)
	mkdir -p $(DEST)
	install -m 0755 $(OUT) $(DEST)/$(OUT).next
	mv -f $(DEST)/$(OUT).next $(DEST)/$(OUT)

clean:
	rm -f $(OUT)

.PHONY: all install clean
