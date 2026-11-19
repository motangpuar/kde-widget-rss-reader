.PHONY: help ci test test-bootstrap simulate-install lint reload precommit

PKG     := plasmoid/io.github.infidel.newscurator
# CI runs with -t . ; the README says -t backend. Keep one and delete the other.
TOPDIR  ?= .

help:
	@echo "make ci                the full gate, same as CI"
	@echo "make test              backend unit tests only"
	@echo "make test-bootstrap    start, stop, adopt, wedge, wipe"
	@echo "make simulate-install  release download and install, for real"
	@echo "make lint              qmllint on the plasmoid UI"
	@echo "make reload            push to the host, restart plasmashell"

ci:
	./scripts/ci-local.sh

test:
	python3 -m unittest discover -s backend/tests -t $(TOPDIR) -v

test-bootstrap:
	./scripts/test-bootstrap.sh

simulate-install:
	./scripts/simulate-install.sh

lint:
	qmllint $(PKG)/contents/ui/*.qml

reload:
	./dev-reload.sh

precommit: ci test-bootstrap
