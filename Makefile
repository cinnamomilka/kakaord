CC ?= clang
CFLAGS = -fobjc-arc -mmacosx-version-min=10.9 -Wall -Wextra -Wno-unused-parameter -Isrc
FRAMEWORKS = -framework Cocoa -framework Foundation -framework Security -framework CFNetwork
LDLIBS = -lz

BUILD = build
OBJ = $(BUILD)/obj
APP = $(BUILD)/Kakaord.app
BINARY = $(APP)/Contents/MacOS/Kakaord
APP_SOURCES = $(wildcard src/*.m)
APP_OBJECTS = $(patsubst src/%.m,$(OBJ)/%.o,$(APP_SOURCES))

.PHONY: all app test probe-wss run clean

all: $(APP)

app: $(APP)

$(APP): $(BINARY) Resources/Info.plist
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	if [ -d Resources/Assets ]; then cp -R Resources/Assets/. $(APP)/Contents/Resources/; fi
	touch $(APP)

$(BINARY): $(APP_OBJECTS)
	mkdir -p $(dir $@)
	$(CC) $(CFLAGS) $(APP_OBJECTS) $(FRAMEWORKS) $(LDLIBS) -o $@

$(OBJ):
	mkdir -p $(OBJ)

$(OBJ)/%.o: src/%.m | $(OBJ)
	$(CC) $(CFLAGS) -MMD -MP -c $< -o $@

$(BUILD)/KATests: tests/KATests.m src/KAModels.m $(wildcard src/KAModels.h)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) tests/KATests.m src/KAModels.m -framework Foundation -o $@

test: $(BUILD)/KATests
	./$(BUILD)/KATests

$(BUILD)/KAWSSProbe: tests/KAWSSProbe.m | $(BUILD)
	$(CC) $(CFLAGS) tests/KAWSSProbe.m -framework Foundation -framework CFNetwork -o $@

probe-wss: $(BUILD)/KAWSSProbe
	./$(BUILD)/KAWSSProbe

run: $(APP)
	open $(APP)

clean:
	rm -rf $(BUILD)

-include $(APP_OBJECTS:.o=.d)
