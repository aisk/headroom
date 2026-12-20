# make test      runs the tests with gjs
# make zip       builds build/<uuid>.shell-extension.zip, as extensions.gnome.org and gnome-extensions take it
# make install   installs the zip for the current user (log out and in, or restart the shell, to load it)
#
# VERSION=1.2.3 make zip sets the version name shown in the Extensions app.

UUID := headroom@aisk.github.io
VERSION ?= 0.0.0
GJS ?= gjs

BUILD := build
STAGE := $(BUILD)/$(UUID)
ZIP := $(BUILD)/$(UUID).shell-extension.zip

SOURCES := extension.js prefs.js stylesheet.css
FOLDERS := script profile probes usage ui

.PHONY: test zip install clean

test:
	$(GJS) -m tests/run.js

zip:
	rm -rf $(STAGE) $(ZIP)
	mkdir -p $(STAGE)/schemas $(STAGE)/core/providers
	cp $(SOURCES) ../LICENSE $(STAGE)/
	cp -R $(FOLDERS) $(STAGE)/
	cp schemas/*.gschema.xml $(STAGE)/schemas/
	# The scripts live once in core/; the extension gets a copy (PROFILE.md §1).
	cp ../core/prelude.xml $(STAGE)/core/
	cp ../core/providers/*.xml $(STAGE)/core/providers/
	sed 's/"version-name": *"[^"]*"/"version-name": "$(VERSION)"/' metadata.json > $(STAGE)/metadata.json
	grep -q '"version-name": "$(VERSION)"' $(STAGE)/metadata.json
	# Python's zipfile is at hand wherever the command line (../cli) builds; `zip` often is not.
	cd $(STAGE) && python3 -m zipfile -c ../$(notdir $(ZIP)) *
	@echo "Built $(ZIP)"

install: zip
	gnome-extensions install --force $(ZIP)

clean:
	rm -rf $(BUILD)
