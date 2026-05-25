.PHONY: test test-parser test-actions test-agenda test-pingparser

# Run all tests
test:
	@cd $(CURDIR) && nvim --headless -l tests/run_tests.lua

# Run parser tests only
test-parser:
	@cd $(CURDIR) && nvim --headless -l tests/parser_spec.lua

# Run actions tests only
test-actions:
	@cd $(CURDIR) && nvim --headless -l tests/actions_spec.lua

# Run agenda tests only
test-agenda:
	@cd $(CURDIR) && nvim --headless -l tests/agenda_spec.lua

# Run pingparser tests only
test-pingparser:
	@cd $(CURDIR) && nvim --headless -l tests/pingparser_spec.lua
