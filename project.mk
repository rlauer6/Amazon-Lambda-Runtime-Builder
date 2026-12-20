RESOLVER = 02packages,https://cpan.openbedrock.net/orepan2

DEPS += TUTORIAL.md

TUTORIAL.md: lib/Amazon/Lambda/Runtime/Builder/Tutorial.pm	
	$(NO_ECHO)pod2markdown $< > $@

