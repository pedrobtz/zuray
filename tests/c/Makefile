# The C tests, built without R. GNU make, run from src/ so that src/Makevars,
# which gives the flags and the list of engine files, applies as it is:
#
#   make -C src -f ../tests/c/Makefile check            build and run the tests
#   make -C src -f ../tests/c/Makefile FLAVOUR=sanitize check
#   make -C src -f ../tests/c/Makefile rfl              the .rfl runner
#   make -C src -f ../tests/c/Makefile FLAVOUR=fuzz CC=<clang with libFuzzer> fuzz
#
# Each flavour has its own objects, under tests/c/build/.
include Makevars

# Upstream's tests run shell commands, which the package's engine refuses.
PKG_CPPFLAGS += -DZURAY_SHELL

FLAVOUR ?= plain
HERE := ../tests/c
BUILD := $(HERE)/build/$(FLAVOUR)
CSTD ?= -std=gnu17
WARN ?= -Wall -pedantic -Wstrict-prototypes

ifeq ($(FLAVOUR),sanitize)
CFLAGS := -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined \
  -fno-sanitize-recover=undefined
else ifeq ($(FLAVOUR),fuzz)
CFLAGS := -O1 -g -fno-omit-frame-pointer -fsanitize=fuzzer-no-link,address,undefined
else
# As R compiles a package.
CFLAGS := -O2 -g -DNDEBUG
endif

ifeq ($(OS),Windows_NT)
EXE := .exe
# The engine recurses deeply; R's own programs have a large stack too.
LDFLAGS += -Wl,--stack,8388608
# And its shell commands go to a POSIX shell, not to cmd.exe.
PKG_CPPFLAGS += -include $(HERE)/win_sh.h
WIN_SH = $(BUILD)/win_sh.o
endif

ENGINE := $(addprefix $(BUILD)/,$(filter-out zuray.o,$(OBJECTS)))
# These engine files are compiled through a shim that can make them fail or stop.
SHIMMED := $(addprefix $(BUILD)/vendor/rayforce/src/, \
  table/domain.o lang/eval.o ops/join.o ops/query.o)
SHIMS := $(addprefix $(BUILD)/,domain_shim.o eval_shim.o join_shim.o query_shim.o)

COMPILE = @mkdir -p $(@D) && $(CC) $(CSTD) $(CFLAGS) $(PKG_CPPFLAGS) -I. $(PKG_CFLAGS)
LINK = $(CC) $(CFLAGS) $(LDFLAGS) -o $@ $^ $(PKG_LIBS) -lm

all: tests rfl
tests: $(BUILD)/test_convert$(EXE) $(BUILD)/test_host$(EXE) $(BUILD)/replay_store$(EXE)
rfl: $(BUILD)/rfl$(EXE)

$(BUILD)/test_host$(EXE): $(BUILD)/test_host.o $(SHIMS) $(filter-out $(SHIMMED),$(ENGINE)) $(WIN_SH)
	$(LINK)
$(BUILD)/test_convert$(EXE): $(BUILD)/test_convert.o $(ENGINE) $(WIN_SH)
	$(LINK)
$(BUILD)/rfl$(EXE): $(BUILD)/rfl.o $(ENGINE) $(WIN_SH)
	$(LINK)

# .github/workflows/fuzz.yaml builds the library so, and links the harness itself.
library: $(BUILD)/libzuray.a
$(BUILD)/libzuray.a: $(ENGINE)
	rm -f $@ && $(AR) rcs $@ $^
fuzz: $(BUILD)/fuzz_store
$(BUILD)/fuzz_store: $(HERE)/fuzz_store.c $(BUILD)/libzuray.a
	$(CC) $(CSTD) $(CFLAGS) -fsanitize=fuzzer $(PKG_CPPFLAGS) -I. $(WARN) -o $@ $^ $(PKG_LIBS) -lm
# The harness without libFuzzer.
$(BUILD)/replay_store$(EXE): $(BUILD)/replay_store.o $(ENGINE) $(WIN_SH)
	$(LINK)
$(BUILD)/replay_store.o: $(HERE)/fuzz_store.c zuray_host.h zuray_convert.h zuray_store.h
	$(COMPILE) $(WARN) -DZT_REPLAY -c $< -o $@

$(BUILD)/vendor/%.o: vendor/%.c zuray_host.h
	$(COMPILE) -c $< -o $@
$(BUILD)/zuray_%.o: zuray_%.c zuray_host.h zuray_convert.h zuray_store.h
	$(COMPILE) $(WARN) -c $< -o $@
$(BUILD)/%_shim.o: $(HERE)/%_shim.c $(HERE)/shim.h zuray_host.h
	$(COMPILE) -I$(HERE) -c $< -o $@
# Without the header that it is the other half of.
$(BUILD)/win_sh.o: $(HERE)/win_sh.c
	@mkdir -p $(@D) && $(CC) $(CSTD) $(CFLAGS) $(WARN) -c $< -o $@
$(BUILD)/domain_shim.o: vendor/rayforce/src/table/domain.c
$(BUILD)/eval_shim.o: vendor/rayforce/src/lang/eval.c
$(BUILD)/join_shim.o: vendor/rayforce/src/ops/join.c $(HERE)/cancel_shim.h
$(BUILD)/query_shim.o: vendor/rayforce/src/ops/query.c $(HERE)/cancel_shim.h
$(BUILD)/test_%.o: $(HERE)/test_%.c $(HERE)/cases.h $(HERE)/shim.h zuray_host.h zuray_convert.h
	$(COMPILE) $(WARN) -c $< -o $@
# rfl.c sees the engine's public header only, and the real stdio.
$(BUILD)/rfl.o: $(HERE)/rfl.c zuray_host.h
	@mkdir -p $(@D) && $(CC) $(CSTD) $(CFLAGS) $(WARN) -Ivendor/rayforce/include -c $< -o $@

# One process per case: the fatal flag is for the life of the process.
check: tests
	@$(HERE)/run-tests.sh $(BUILD)/test_convert$(EXE)
	@$(HERE)/run-tests.sh $(BUILD)/test_host$(EXE)
	@$(BUILD)/replay_store$(EXE) $(HERE)/seeds/*

clean:
	rm -rf $(HERE)/build

.PHONY: all tests rfl library fuzz check clean
