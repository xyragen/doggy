PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(PREFIX)/share
MANDIR ?= $(DATADIR)/man
APPDIR ?= $(DATADIR)/applications
ICONDIR ?= $(DATADIR)/pixmaps
ICONSDIR ?= $(DATADIR)/icons/hicolor/256x256/apps
SHADERDIR ?= $(DATADIR)/doggy/shaders
DESTDIR ?=
ODIN ?= odin

SOURCES := $(shell find . -name '*.odin' -not -path './tests/*' -not -path './bin/*')

.PHONY: all build test clean install uninstall

all: build

build: bin/doggy bin/doggyd

bin/doggy: $(SOURCES) shaders/cell.vert shaders/cell.frag
	mkdir -p bin
	$(ODIN) build . -out:bin/doggy

bin/doggyd: $(SOURCES)
	mkdir -p bin
	$(ODIN) build doggyd -out:bin/doggyd

test:
	$(ODIN) test tests
	$(ODIN) test .

clean:
	rm -rf bin

install: build
	install -d $(DESTDIR)$(BINDIR) $(DESTDIR)$(SHADERDIR) $(DESTDIR)$(APPDIR) $(DESTDIR)$(ICONDIR) $(DESTDIR)$(ICONSDIR) $(DESTDIR)$(MANDIR)/man1
	install -m 755 bin/doggy $(DESTDIR)$(BINDIR)/doggy
	install -m 755 bin/doggyd $(DESTDIR)$(BINDIR)/doggyd
	install -m 644 shaders/cell.vert shaders/cell.frag $(DESTDIR)$(SHADERDIR)/
	install -m 644 assets/logo.png $(DESTDIR)$(ICONDIR)/doggy.png
	install -m 644 assets/logo-256.png $(DESTDIR)$(ICONSDIR)/doggy.png
	install -m 644 doggy.desktop $(DESTDIR)$(APPDIR)/doggy.desktop
	install -m 644 docs/doggy.1 $(DESTDIR)$(MANDIR)/man1/doggy.1
	install -m 644 docs/doggyd.1 $(DESTDIR)$(MANDIR)/man1/doggyd.1

uninstall:
	rm -f $(DESTDIR)$(BINDIR)/doggy $(DESTDIR)$(BINDIR)/doggyd
	rm -f $(DESTDIR)$(SHADERDIR)/cell.vert $(DESTDIR)$(SHADERDIR)/cell.frag
	rm -f $(DESTDIR)$(APPDIR)/doggy.desktop $(DESTDIR)$(ICONDIR)/doggy.png $(DESTDIR)$(ICONSDIR)/doggy.png
	rm -f $(DESTDIR)$(MANDIR)/man1/doggy.1 $(DESTDIR)$(MANDIR)/man1/doggyd.1
	-rmdir $(DESTDIR)$(SHADERDIR) $(DESTDIR)$(DATADIR)/doggy $(DESTDIR)$(ICONSDIR) 2>/dev/null || true
