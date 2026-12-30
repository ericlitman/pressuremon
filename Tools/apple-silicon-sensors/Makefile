CC := clang
CFLAGS ?= -O2 -Wall -Wextra -Wpedantic

all: apple-silicon-sensors.plugin

apple-silicon-sensors.plugin: apple_silicon_sensors.m
	$(CC) -arch arm64 $(CFLAGS) -fobjc-arc "$<" -framework IOKit -framework CoreFoundation -framework Foundation -lIOReport -o "$@"

clean:
	rm -f apple-silicon-sensors.plugin
