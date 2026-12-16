# SkyKite: pure Swift single-process macOS app.
.PHONY: app app-debug open test doctor demo clean help

help:
	@echo "make app         build standalone SkyKite.app (release)"
	@echo "make app-debug   build standalone SkyKite.app (debug, faster)"
	@echo "make open        open app/build/SkyKite.app"
	@echo "make test        run the Swift test suite"
	@echo "make doctor      check macOS permissions and display geometry"
	@echo "make demo        run an offline scripted dry-run in the terminal"
	@echo "make clean       remove build output"

app:
	scripts/install.sh

app-debug:
	scripts/install.sh --debug

open:
	open app/build/SkyKite.app

test:
	app/scripts/test.sh

doctor:
	swift run --package-path app skykite-client doctor

demo:
	swift run --package-path app skykite-client run --provider fake:demo --mode dry-run --demo-frame --text "Run a quick offline demo"

clean:
	rm -rf app/build app/.build
