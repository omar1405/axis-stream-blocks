# axis-stream-blocks: lint, regression against the Python models, figures, PPA report.
# Needs python3 (matplotlib), iverilog/vvp and verilator. `make synth` also needs yosys.
# On Windows use: make PY=python

PY ?= python3

.PHONY: all test quick lint synth figures ppa-report clean
all: lint test

test:            ## full regression: every block, every clock of the single-clock blocks
	$(PY) scripts/run_tests.py

quick:           ## short subset (a few seconds)
	$(PY) scripts/run_tests.py --quick

lint:            ## Verilator -Wall on every block over parameter corners
	$(PY) scripts/lint.py

synth:           ## Yosys: RAM inference checks and every PPA configuration
	$(PY) scripts/synth_check.py --all

figures:
	$(PY) scripts/make_figures.py

ppa-report:      ## README table and docs/img/ppa.png from ppa/results/*.csv
	$(PY) scripts/ppa_report.py

clean:
	rm -rf build
