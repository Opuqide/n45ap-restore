SDK  ?= /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MobileDevice.sdk
SDKFW := $(SDK)/System/Library/PrivateFrameworks
MD    := MobileDevice.framework/Versions/A/MobileDevice

# Use the SDK's own framework, not the one macOS installs: the current release cannot
# open 1.x recovery mode (see README). The SDK's is x86_64 only, so this needs Rosetta.
ARCH  := -arch x86_64 -mmacosx-version-min=10.15

CFLAGS  := -fobjc-arc -Wall -Wextra -Wno-unused-parameter -O2 -g $(ARCH) \
           -Ishim -isystem $(SDK)/usr/local/include \
           -iframework $(SDKFW)
LDFLAGS := $(ARCH) -framework Foundation -framework IOKit \
           -F$(SDKFW) -framework MobileDevice \
           -Wl,-headerpad_max_install_names
OBJS    := main.o firmware.o restore.o sdkfix.o usbmux.o agents.o

restore114: $(OBJS)
	$(CC) $(OBJS) $(LDFLAGS) -o $@
	install_name_tool -change /System/Library/PrivateFrameworks/$(MD) $(SDKFW)/$(MD) $@
	codesign -f -s - $@

%.o: %.m firmware.h restore.h
	$(CC) $(CFLAGS) -c $< -o $@

test: restore114 agents_test
	./test.sh

# Uses stand-in names, so the tests never touch the real agents.
agents_test: agents_test.m agents.m restore.h firmware.h
	$(CC) -fobjc-arc -Wall -O2 -mmacosx-version-min=10.15 -framework Foundation \
	    '-DAGENT_NAMES="r114standin1","r114standin2"' agents_test.m agents.m -o $@

clean:
	rm -f restore114 agents_test $(OBJS)

.PHONY: test clean
.DELETE_ON_ERROR:
